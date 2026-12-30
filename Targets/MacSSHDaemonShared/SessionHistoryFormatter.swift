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

    /// Zero-regex single-pass UTF-8 ANSI CSI/OSC stripper.
    public static func stripANSI(_ text: String) -> String {
        guard text.utf8.contains(0x1B) else { return text }
        var output: [UInt8] = []
        output.reserveCapacity(text.utf8.count)
        let bytes = Array(text.utf8)
        let n = bytes.count
        var i = 0
        while i < n {
            if bytes[i] == 0x1B, i + 1 < n {
                let next = bytes[i + 1]
                if next == 0x5B { // '[' CSI sequence: \x1B\[[0-9;?]*[a-zA-Z]
                    var j = i + 2
                    while j < n {
                        let b = bytes[j]
                        if (b >= 0x30 && b <= 0x39) || b == 0x3B || b == 0x3F {
                            j += 1
                        } else {
                            break
                        }
                    }
                    if j < n {
                        let term = bytes[j]
                        if (term >= 0x41 && term <= 0x5A) || (term >= 0x61 && term <= 0x7A) {
                            i = j + 1
                            continue
                        }
                    }
                } else if next == 0x5D { // ']' OSC sequence: \x1B\][^\x07\x1B]*(?:\x07|\x1B\\)
                    var j = i + 2
                    while j < n && bytes[j] != 0x07 && bytes[j] != 0x1B {
                        j += 1
                    }
                    if j < n {
                        if bytes[j] == 0x07 {
                            i = j + 1
                            continue
                        } else if bytes[j] == 0x1B, j + 1 < n, bytes[j + 1] == 0x5C {
                            i = j + 2
                            continue
                        }
                    }
                }
            }
            output.append(bytes[i])
            i += 1
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func isPlainBlank(_ line: Substring) -> Bool {
        let stripped = stripANSI(String(line))
        for scalar in stripped.unicodeScalars {
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                return false
            }
        }
        return true
    }

    private static func isFilteredNoiseLine(_ plainLine: String) -> Bool {
        if (plainLine.contains("Quitted at") || plainLine.contains("Restored at")) &&
           (plainLine.contains("───") || plainLine.contains("——")) {
            return true
        }
        if plainLine.hasPrefix("Last login:") {
            return true
        }
        return false
    }

    public static func sanitizeHistoryText(_ rawText: String) -> String {
        let lines = rawText.split(separator: "\n", omittingEmptySubsequences: false)
        var cleaned: [Substring] = []
        cleaned.reserveCapacity(lines.count)
        var firstNonEmpty: Int? = nil
        var lastNonEmpty: Int = -1

        for line in lines {
            let plainLine = stripANSI(String(line)).trimmingCharacters(in: .whitespacesAndNewlines)
            if plainLine.isEmpty {
                cleaned.append(line)
                continue
            }
            if isFilteredNoiseLine(plainLine) {
                continue
            }
            if firstNonEmpty == nil {
                firstNonEmpty = cleaned.count
            }
            lastNonEmpty = cleaned.count
            cleaned.append(line)
        }

        guard let start = firstNonEmpty, start <= lastNonEmpty else {
            return ""
        }
        return cleaned[start...lastNonEmpty].joined(separator: "\n")
    }

    public static func nonEmptyLineCount(in text: String) -> Int {
        var count = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !isPlainBlank(line) {
                count += 1
            }
        }
        return count
    }

    public static func formattedRestorePayload(
        historyText: String,
        quittedAt: Date,
        lineLimit: Int = 1000,
        restoredAt: Date = Date()
    ) -> String? {
        let effectiveLimit = min(max(lineLimit, 100), 50_000)
        let allLines = historyText.split(separator: "\n", omittingEmptySubsequences: false)
        // Inspect at most the trailing window (with small headroom for stripped dividers/blanks)
        // so oversized logs do not scan discarded head lines.
        let scanStart = allLines.count > effectiveLimit + 64 ? (allLines.count - effectiveLimit - 64) : 0

        var keptLines: [Substring] = []
        keptLines.reserveCapacity(min(allLines.count - scanStart, effectiveLimit + 64))
        var isNonEmptyFlags: [Bool] = []
        isNonEmptyFlags.reserveCapacity(min(allLines.count - scanStart, effectiveLimit + 64))

        var firstNonEmpty: Int? = nil
        var lastNonEmpty: Int = -1

        for idx in scanStart..<allLines.count {
            let line = allLines[idx]
            let plainLine = stripANSI(String(line)).trimmingCharacters(in: .whitespacesAndNewlines)
            if plainLine.isEmpty {
                keptLines.append(line)
                isNonEmptyFlags.append(false)
                continue
            }
            if isFilteredNoiseLine(plainLine) {
                continue
            }
            if firstNonEmpty == nil {
                firstNonEmpty = keptLines.count
            }
            lastNonEmpty = keptLines.count
            keptLines.append(line)
            isNonEmptyFlags.append(true)
        }

        guard let trimStart = firstNonEmpty, trimStart <= lastNonEmpty else {
            return nil
        }

        let trimmedCount = lastNonEmpty - trimStart + 1
        let capStart = trimmedCount > effectiveLimit ? (lastNonEmpty - effectiveLimit + 1) : trimStart

        var nonEmptyCount = 0
        for idx in capStart...lastNonEmpty {
            if isNonEmptyFlags[idx] {
                nonEmptyCount += 1
            }
        }
        guard nonEmptyCount >= minimumNonEmptyLineCount else { return nil }

        let contentToRestore = keptLines[capStart...lastNonEmpty].joined(separator: "\n")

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
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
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
