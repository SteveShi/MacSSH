import Foundation

struct SSHConnection: Identifiable, Hashable, Codable {
    let id: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    var keyPath: String?
    var usePublicKey: Bool = false
    var history: [ConnectionHistoryEntry]? = []
    var themeName: String? = nil

    init(id: UUID = UUID(), name: String, host: String, port: Int, username: String, keyPath: String? = nil, usePublicKey: Bool = false, history: [ConnectionHistoryEntry]? = [], themeName: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.keyPath = keyPath
        self.usePublicKey = usePublicKey
        self.history = history
        self.themeName = themeName
    }

    static let maxHistoryEntries = 10

    var displayName: String {
        "\(name) (\(username)@\(host))"
    }

    var keychainAccount: String {
        id.uuidString
    }

    mutating func appendHistory(isSuccess: Bool, timestamp: Date = Date()) {
        var current = history ?? []
        current.insert(ConnectionHistoryEntry(timestamp: timestamp, isSuccess: isSuccess), at: 0)
        if current.count > Self.maxHistoryEntries {
            current = Array(current.prefix(Self.maxHistoryEntries))
        }
        history = current
    }

    var defaultKeyPath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            ".ssh/id_ed25519",
            ".ssh/id_ecdsa",
            ".ssh/id_rsa",
            ".ssh/id_dsa"
        ]
        for candidate in candidates {
            let path = home.appendingPathComponent(candidate).path
            if FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }
}

struct ConnectionHistoryEntry: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    let timestamp: Date
    let isSuccess: Bool
}
