import Foundation

/// Manages persistent storage of scrollback history for local terminal tabs.
/// Data is stored under `~/Library/Application Support/MacSSH/local_session_history/`.
@MainActor
public final class SessionHistoryStore {
    public static let shared = SessionHistoryStore()

    public struct Metadata: Codable, Sendable {
        public let quittedAt: Date
        public let tabName: String

        public init(quittedAt: Date, tabName: String) {
            self.quittedAt = quittedAt
            self.tabName = tabName
        }
    }

    private let fileManager = FileManager.default
    private let historyDir: URL

    private init() {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        self.historyDir = appSupport.appendingPathComponent("MacSSH/local_session_history")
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
        historyDir.appendingPathComponent("\(tabID.uuidString).txt")
    }

    private func metaFileURL(for tabID: UUID) -> URL {
        historyDir.appendingPathComponent("\(tabID.uuidString).meta.json")
    }

    /// Maximum persisted scrollback payload per tab (2 MiB) to prevent launch stalls on huge single lines.
    nonisolated public static let maxHistoryByteCount = 2 * 1024 * 1024

    /// Truncates `text` to its trailing `maxBytes` UTF-8 bytes aligned on a valid Unicode scalar boundary.
    nonisolated public static func truncateTailUTF8(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let utf8 = text.utf8
        let count = utf8.count
        guard count > maxBytes else { return text }
        var idx = utf8.index(utf8.startIndex, offsetBy: count - maxBytes)
        while idx < utf8.endIndex && (utf8[idx] & 0xC0) == 0x80 {
            idx = utf8.index(after: idx)
        }
        return String(text[idx...])
    }

    /// Saves the scrollback text and metadata for a specific tab.
    public func save(tabID: UUID, text: String, metadata: Metadata) {
        ensureDirectoryExists()
        let boundedText = Self.truncateTailUTF8(text, maxBytes: Self.maxHistoryByteCount)
        let trimmed = boundedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            remove(tabID: tabID)
            return
        }

        let textURL = textFileURL(for: tabID)
        let metaURL = metaFileURL(for: tabID)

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

    private nonisolated static let ansiRegex = try? NSRegularExpression(
        pattern: #"\x1B\[[0-9;?]*[a-zA-Z]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)"#,
        options: []
    )

    /// Strips ANSI escape sequences (SGR, OSC, CSI) for plain text analysis.
    nonisolated public static func stripANSI(_ text: String) -> String {
        guard let regex = ansiRegex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// Strips transient system banners and legacy divider artifacts from history text.
    nonisolated public static func sanitizeHistoryText(_ rawText: String) -> String {
        let lines = rawText.components(separatedBy: "\n")
        var cleaned: [String] = []
        for line in lines {
            let plainLine = stripANSI(line).trimmingCharacters(in: .whitespaces)
            if plainLine.isEmpty {
                cleaned.append(line)
                continue
            }
            if (plainLine.contains("Quitted at") || plainLine.contains("Restored at")) &&
               (plainLine.contains("───") || plainLine.contains("——")) {
                continue
            }
            if plainLine.hasPrefix("Last login:") {
                continue
            }
            cleaned.append(line)
        }
        while let first = cleaned.first, stripANSI(first).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cleaned.removeFirst()
        }
        while let last = cleaned.last, stripANSI(last).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cleaned.removeLast()
        }
        return cleaned.joined(separator: "\n")
    }

    /// Generates a restore bootstrap inline command for a local terminal tab if history is present.
    /// Uses an atomic inline shell pipeline instead of a secondary script to avoid double-spawning
    /// login shells and loading user shell configuration twice.
    nonisolated public static func prepareHistoryRestoreCommand(
        tabID: UUID,
        historyText: String,
        quittedAt: Date,
        lineLimit: Int = 1000,
        restoredAt: Date = Date()
    ) -> String? {
        let cleaned = sanitizeHistoryText(historyText)
        guard !cleaned.isEmpty else { return nil }

        let rawLines = cleaned.components(separatedBy: "\n")
        let effectiveLimit = min(max(lineLimit, 100), 50_000)
        let cappedLines = rawLines.count > effectiveLimit ? Array(rawLines.suffix(effectiveLimit)) : rawLines
        guard cappedLines.count > 3 else { return nil }
        let contentToRestore = cappedLines.joined(separator: "\n")

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MM/dd HH:mm"
        let quitStr = dateFormatter.string(from: quittedAt)
        let restoreStr = dateFormatter.string(from: restoredAt)

        let dividerQuit = "\u{1B}[90m─── >_* Quitted at \(quitStr) ───\u{1B}[0m"
        let dividerRestore = "\u{1B}[90m─── >_* Restored at \(restoreStr) ───\u{1B}[0m"

        let combined = """
        \(contentToRestore)

        \(dividerQuit)

        \(dividerRestore)

        """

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
