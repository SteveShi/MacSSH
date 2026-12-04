import Foundation
import os

private let snippetLog = Logger(subsystem: "com.steveshi.macssh", category: "SnippetStore")

public enum SnippetStore {
    private static var fileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MacSSH", isDirectory: true)
        return dir.appendingPathComponent("snippets.json")
    }

    public static func load() -> [Snippet] {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return defaultSnippets()
        }
        guard let data = try? Data(contentsOf: url) else {
            return defaultSnippets()
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([Snippet].self, from: data)
        } catch {
            snippetLog.error("Failed to decode snippets: \(error.localizedDescription, privacy: .public)")
            return defaultSnippets()
        }
    }

    public static func save(_ snippets: [Snippet]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(snippets)
            try ConnectionsStore.writeSecureAtomically(data, to: fileURL, directoryPermissions: 0o700)
        } catch {
            snippetLog.error("Failed to save snippets: \(error.localizedDescription, privacy: .public)")
        }
    }

    public static func defaultSnippets() -> [Snippet] {
        [
            Snippet(title: String(localized: "Docker Containers"), command: "docker ps -a", autoExecute: true, category: "Docker"),
            Snippet(title: String(localized: "System Monitor (htop)"), command: "htop", autoExecute: true, category: String(localized: "System")),
            Snippet(title: String(localized: "Disk Space"), command: "df -h", autoExecute: true, category: String(localized: "System")),
            Snippet(title: String(localized: "Memory Usage"), command: "free -h", autoExecute: true, category: String(localized: "System")),
            Snippet(title: String(localized: "System Logs"), command: "journalctl -xe -n 50", autoExecute: true, category: String(localized: "Diagnostics")),
            Snippet(title: String(localized: "Open Ports"), command: "ss -tulpn", autoExecute: true, category: String(localized: "Network")),
            Snippet(title: String(localized: "Git Status & Recent Commits"), command: "git status && git log -n 5 --oneline", autoExecute: true, category: "Git")
        ]
    }
}
