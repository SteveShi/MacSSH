import Darwin
import Foundation

public struct SessionHistoryMetadata: Codable, Sendable, Equatable {
    public let quittedAt: Date
    public let tabName: String

    public init(quittedAt: Date, tabName: String) {
        self.quittedAt = quittedAt
        self.tabName = tabName
    }
}

public enum SessionHistoryFormatter {
    public static let maxHistoryByteCount = 2 * 1024 * 1024
    public static let maxMetadataByteCount = 64 * 1024
    public static let minimumNonEmptyLineCount = 3

    private static let ansiRegex = try? NSRegularExpression(
        pattern: #"\x1B\[[0-9;?]*[a-zA-Z]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)"#,
        options: []
    )

    public static var defaultHistoryDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["MACSSH_HISTORY_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("MacSSH/local_session_history", isDirectory: true)
    }

    public static func textFileURL(for tabID: UUID, in directory: URL = defaultHistoryDirectory) -> URL {
        directory.appendingPathComponent("\(tabID.uuidString).txt")
    }

    public static func metaFileURL(for tabID: UUID, in directory: URL = defaultHistoryDirectory) -> URL {
        directory.appendingPathComponent("\(tabID.uuidString).meta.json")
    }

    public static func truncateTailUTF8(_ text: String, maxBytes: Int) -> String {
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

    public static func stripANSI(_ text: String) -> String {
        guard let regex = ansiRegex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    public static func sanitizeHistoryText(_ rawText: String) -> String {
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

    public static func nonEmptyLineCount(in text: String) -> Int {
        text.components(separatedBy: "\n").reduce(into: 0) { count, line in
            if !stripANSI(line).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                count += 1
            }
        }
    }

    public static func formattedRestorePayload(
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
        let contentToRestore = cappedLines.joined(separator: "\n")
        guard nonEmptyLineCount(in: contentToRestore) >= minimumNonEmptyLineCount else { return nil }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "MM/dd HH:mm"
        let quitStr = dateFormatter.string(from: quittedAt)
        let restoreStr = dateFormatter.string(from: restoredAt)

        let dividerQuit = "\u{1B}[90m─── >_* Quitted at \(quitStr) ───\u{1B}[0m"
        let dividerRestore = "\u{1B}[90m─── >_* Restored at \(restoreStr) ───\u{1B}[0m"

        return """
        \(contentToRestore)

        \(dividerQuit)

        \(dividerRestore)

        """
    }

    public static func loadFormattedRestorePayload(
        tabID: UUID,
        lineLimit: Int = 1000,
        historyDirectory: URL? = nil,
        restoredAt: Date = Date()
    ) -> String? {
        let dir = historyDirectory ?? defaultHistoryDirectory
        let textURL = textFileURL(for: tabID, in: dir)
        let metaURL = metaFileURL(for: tabID, in: dir)

        guard let textData = readRegularOwnedFile(atPath: textURL.path, maxBytes: maxHistoryByteCount),
              let metaData = readRegularOwnedFile(atPath: metaURL.path, maxBytes: maxMetadataByteCount),
              let historyText = String(data: textData, encoding: .utf8) else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let metadata = try? decoder.decode(SessionHistoryMetadata.self, from: metaData) else {
            return nil
        }

        return formattedRestorePayload(
            historyText: historyText,
            quittedAt: metadata.quittedAt,
            lineLimit: lineLimit,
            restoredAt: restoredAt
        )
    }

    private static func readRegularOwnedFile(atPath path: String, maxBytes: Int) -> Data? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid() else {
            return nil
        }

        let expectedSize = Int(min(Int64(maxBytes), max(0, st.st_size)))
        var result = Data(capacity: expectedSize)
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while result.count < maxBytes {
            let chunkLimit = min(buffer.count, maxBytes - result.count)
            let n = Darwin.read(fd, &buffer, chunkLimit)
            if n > 0 {
                result.append(buffer, count: n)
                continue
            }
            if n == 0 {
                break
            }
            if errno == EINTR {
                continue
            }
            return nil
        }
        return result
    }
}
