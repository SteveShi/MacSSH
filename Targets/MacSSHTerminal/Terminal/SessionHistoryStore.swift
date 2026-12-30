import Foundation

/// Manages persistent storage of scrollback history for local terminal tabs.
/// Data is stored under `~/Library/Application Support/MacSSH/local_session_history/`.
@MainActor
public final class SessionHistoryStore {
    public static let shared = SessionHistoryStore()

    public typealias Metadata = SessionHistoryMetadata

    private let fileManager = FileManager.default
    private let historyDir: URL
    private nonisolated let ioQueue = DispatchQueue(
        label: "com.steveshi.macssh.session-history",
        qos: .utility
    )

    public init(historyDirectory: URL? = nil) {
        self.historyDir = historyDirectory ?? SessionHistoryFormatter.defaultHistoryDirectory
        ensureDirectoryExists()
    }

    private func ensureDirectoryExists() {
        if !fileManager.fileExists(atPath: historyDir.path) {
            try? fileManager.createDirectory(at: historyDir, withIntermediateDirectories: true)
        }
        // Always enforce owner-only permissions on scrollback history directory.
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: historyDir.path)
    }

    private func textFileURL(for tabID: UUID) -> URL {
        SessionHistoryFormatter.textFileURL(for: tabID, in: historyDir)
    }

    private func metaFileURL(for tabID: UUID) -> URL {
        SessionHistoryFormatter.metaFileURL(for: tabID, in: historyDir)
    }

    nonisolated public static var maxHistoryByteCount: Int {
        SessionHistoryFormatter.maxHistoryByteCount
    }

    nonisolated public static func truncateTailUTF8(_ text: String, maxBytes: Int) -> String {
        SessionHistoryFormatter.truncateTailUTF8(text, maxBytes: maxBytes)
    }

    /// Drains any queued background snapshots before a synchronous forced save (e.g. app exit).
    public func flushPendingSaves() {
        ioQueue.sync {}
    }

    /// Saves the scrollback text and metadata for a specific tab.
    public func save(tabID: UUID, text: String, metadata: Metadata) {
        Self.writeHistoryFiles(tabID: tabID, text: text, metadata: metadata, historyDir: historyDir)
    }

    /// Offloads ANSI sanitization, threshold check, and atomic history persistence off `@MainActor`.
    public func saveSnapshotAsync(
        tabID: UUID,
        rawText: String,
        tabName: String,
        quittedAt: Date,
        connectedAt: Date
    ) {
        let dir = historyDir
        ioQueue.async {
            let cleaned = SessionHistoryFormatter.sanitizeHistoryText(rawText)
            let nonEmptyCount = SessionHistoryFormatter.nonEmptyLineCount(in: cleaned)
            if nonEmptyCount == 0 && quittedAt.timeIntervalSince(connectedAt) < 2.0 {
                return
            }
            guard nonEmptyCount >= SessionHistoryFormatter.minimumNonEmptyLineCount else {
                Self.removeHistoryFiles(tabID: tabID, historyDir: dir)
                return
            }
            let metadata = Metadata(quittedAt: quittedAt, tabName: tabName)
            Self.writeHistoryFiles(tabID: tabID, text: cleaned, metadata: metadata, historyDir: dir)
        }
    }

    nonisolated private static func writeHistoryFiles(
        tabID: UUID,
        text: String,
        metadata: Metadata,
        historyDir: URL
    ) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: historyDir.path) {
            try? fm.createDirectory(at: historyDir, withIntermediateDirectories: true)
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: historyDir.path)

        let boundedText = truncateTailUTF8(text, maxBytes: maxHistoryByteCount)
        let trimmed = boundedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            removeHistoryFiles(tabID: tabID, historyDir: historyDir)
            return
        }

        let textURL = SessionHistoryFormatter.textFileURL(for: tabID, in: historyDir)
        let metaURL = SessionHistoryFormatter.metaFileURL(for: tabID, in: historyDir)

        do {
            try ConnectionsStore.writeSecureAtomically(Data(boundedText.utf8), to: textURL, directoryPermissions: 0o700)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let metaData = try encoder.encode(metadata)
            try ConnectionsStore.writeSecureAtomically(metaData, to: metaURL, directoryPermissions: 0o700)
        } catch {
            NSLog("[SessionHistoryStore] Failed to save history for tab \(tabID): \(error)")
        }
    }

    nonisolated private static func removeHistoryFiles(tabID: UUID, historyDir: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: SessionHistoryFormatter.textFileURL(for: tabID, in: historyDir))
        try? fm.removeItem(at: SessionHistoryFormatter.metaFileURL(for: tabID, in: historyDir))
    }

    public func hasHistory(tabID: UUID) -> Bool {
        fileManager.fileExists(atPath: textFileURL(for: tabID).path)
            && fileManager.fileExists(atPath: metaFileURL(for: tabID).path)
    }

    /// Loads the saved scrollback text and metadata for a tab, if available.
    public func load(tabID: UUID) -> (text: String, metadata: Metadata)? {
        let textURL = textFileURL(for: tabID)
        let metaURL = metaFileURL(for: tabID)

        guard fileManager.fileExists(atPath: textURL.path),
              fileManager.fileExists(atPath: metaURL.path),
              let text = try? String(contentsOf: textURL, encoding: .utf8),
              let metaData = try? Data(contentsOf: metaURL) else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let metadata = try? decoder.decode(Metadata.self, from: metaData) else {
            return nil
        }

        return (text, metadata)
    }

    /// Removes history files for the specified tab ID.
    public func remove(tabID: UUID) {
        let textURL = textFileURL(for: tabID)
        let metaURL = metaFileURL(for: tabID)
        try? fileManager.removeItem(at: textURL)
        try? fileManager.removeItem(at: metaURL)
    }

    /// Cleans up orphaned history files not associated with any active tab ID.
    public func prune(activeTabIDs: Set<UUID>) {
        guard let contents = try? fileManager.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil) else {
            return
        }

        for fileURL in contents {
            var rawName = fileURL.lastPathComponent
            if rawName.hasSuffix(".meta.json") {
                rawName = String(rawName.dropLast(".meta.json".count))
            } else if rawName.hasSuffix(".txt") {
                rawName = String(rawName.dropLast(".txt".count))
            } else {
                continue
            }
            if let uuid = UUID(uuidString: rawName), !activeTabIDs.contains(uuid) {
                try? fileManager.removeItem(at: fileURL)
            }
        }
    }

    /// Clears all saved session history files.
    public func clearAll() {
        guard let contents = try? fileManager.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil) else {
            return
        }
        for fileURL in contents {
            try? fileManager.removeItem(at: fileURL)
        }
    }

    // MARK: - History Sanitization & Restore Helpers

    nonisolated public static func stripANSI(_ text: String) -> String {
        SessionHistoryFormatter.stripANSI(text)
    }

    nonisolated public static func sanitizeHistoryText(_ rawText: String) -> String {
        SessionHistoryFormatter.sanitizeHistoryText(rawText)
    }

    /// Generates a restore bootstrap inline command for a direct (non-daemon) local terminal tab.
    nonisolated public static func prepareHistoryRestoreCommand(
        tabID: UUID,
        historyText: String,
        quittedAt: Date,
        lineLimit: Int = 1000,
        restoredAt: Date = Date()
    ) -> String? {
        guard let combined = SessionHistoryFormatter.formattedRestorePayload(
            historyText: historyText,
            quittedAt: quittedAt,
            lineLimit: lineLimit,
            restoredAt: restoredAt
        ) else {
            return nil
        }

        let tmpTxtURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macssh_restore_\(tabID.uuidString).txt")

        do {
            try ConnectionsStore.writeSecureAtomically(
                Data(combined.utf8),
                to: tmpTxtURL,
                directoryPermissions: nil
            )
        } catch {
            NSLog("[MacSSH] Failed to write restore history file: \(error)")
            return nil
        }

        let userShell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let escapedTxtPath = ShellQuoting.quote(tmpTxtURL.path)
        let escapedShell = ShellQuoting.quote(userShell)

        return "/bin/sh -c 'if [ -f \"$1\" ]; then /bin/cat \"$1\"; /bin/rm -f \"$1\"; fi; exec \"$2\" -l' _ \(escapedTxtPath) \(escapedShell)"
    }
}
