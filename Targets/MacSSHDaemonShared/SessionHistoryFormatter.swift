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

    /// Splits text on UTF-8 LF (`0x0A`) and strips one trailing CR (`0x0D`) per line.
    /// Avoids Swift's `String.split(separator: "\n")`, which treats `"\r\n"` as a single
    /// grapheme cluster and fails to split CRLF output from Ghostty's VT formatter.
    private static func splitLines(_ text: String) -> [Substring] {
        let utf8 = text.utf8
        var lines: [Substring] = []
        var lineStart = utf8.startIndex
        var i = lineStart
        while i < utf8.endIndex {
            if utf8[i] == 0x0A {
                var lineEnd = i
                if lineEnd > lineStart {
                    let prev = utf8.index(before: lineEnd)
                    if utf8[prev] == 0x0D {
                        lineEnd = prev
                    }
                }
                lines.append(text[lineStart..<lineEnd])
                i = utf8.index(after: i)
                lineStart = i
            } else {
                i = utf8.index(after: i)
            }
        }
        var finalEnd = utf8.endIndex
        if finalEnd > lineStart {
            let prev = utf8.index(before: finalEnd)
            if utf8[prev] == 0x0D {
                finalEnd = prev
            }
        }
        lines.append(text[lineStart..<finalEnd])
        return lines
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
                if next == 0x5B { // '[' CSI sequence: \x1B\[[\x30-\x3F]*[\x20-\x2F]*[\x40-\x7E]
                    var j = i + 2
                    while j < n && bytes[j] >= 0x30 && bytes[j] <= 0x3F {
                        j += 1
                    }
                    while j < n && bytes[j] >= 0x20 && bytes[j] <= 0x2F {
                        j += 1
                    }
                    if j < n && bytes[j] >= 0x40 && bytes[j] <= 0x7E {
                        i = j + 1
                        continue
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
        let lines = splitLines(rawText)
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
        for line in splitLines(text) {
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
        restoredAt: Date = Date(),
        useCRLF: Bool = false
    ) -> String? {
        let effectiveLimit = min(max(lineLimit, 100), 50_000)
        let allLines = splitLines(historyText)

        var trailingEnd = allLines.count - 1
        while trailingEnd >= 0 {
            let plain = stripANSI(String(allLines[trailingEnd])).trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty && !isFilteredNoiseLine(plain) {
                break
            }
            trailingEnd -= 1
        }
        guard trailingEnd >= 0 else { return nil }

        // Anchor the scan window to the last real content line so trailing blank viewport rows
        // never squeeze out history lines.
        let activeCount = trailingEnd + 1
        let scanStart = activeCount > effectiveLimit + 64 ? (activeCount - effectiveLimit - 64) : 0

        var keptLines: [Substring] = []
        keptLines.reserveCapacity(min(activeCount - scanStart, effectiveLimit + 64))
        var isNonEmptyFlags: [Bool] = []
        isNonEmptyFlags.reserveCapacity(min(activeCount - scanStart, effectiveLimit + 64))

        var firstNonEmpty: Int? = nil
        var lastNonEmpty: Int = -1

        for idx in scanStart...trailingEnd {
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

        let newline = useCRLF ? "\r\n" : "\n"
        let contentToRestore = keptLines[capStart...lastNonEmpty].joined(separator: newline)

        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "MM/dd HH:mm"
        let quitStr = dateFormatter.string(from: quittedAt)
        let restoreStr = dateFormatter.string(from: restoredAt)

        let dividerQuit = "\u{1B}[90m─── >_* Quitted at \(quitStr) ───\u{1B}[0m"
        let dividerRestore = "\u{1B}[90m─── >_* Restored at \(restoreStr) ───\u{1B}[0m"

        return "\(contentToRestore)\(newline)\(newline)\(dividerQuit)\(newline)\(newline)\(dividerRestore)\(newline)"
    }

    public static func loadFormattedRestorePayload(
        tabID: UUID,
        lineLimit: Int = 1000,
        historyDirectory: URL? = nil,
        restoredAt: Date = Date(),
        useCRLF: Bool = false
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
            restoredAt: restoredAt,
            useCRLF: useCRLF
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
