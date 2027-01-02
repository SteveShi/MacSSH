import Foundation
import os

private let bundleLog = Logger(subsystem: "com.steveshi.macssh", category: "DataBundleCodec")

struct MacSSHDataBundle: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int
    var exportedAt: Date
    var connections: [SSHConnection]
    var snippets: [Snippet]

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        connections: [SSHConnection],
        snippets: [Snippet]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.connections = connections
        self.snippets = snippets
    }
}

struct DecodedDataBundle: Equatable, Sendable {
    let schemaVersion: Int
    let connections: [SSHConnection]
    /// `nil` when decoded from a legacy connections-only JSON array so callers preserve existing snippets.
    let snippets: [Snippet]?

    var isLegacyConnectionsOnly: Bool {
        snippets == nil
    }
}

enum DataBundleCodec {
    static func encode(_ bundle: MacSSHDataBundle) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(bundle)
    }

    static func decode(_ data: Data) throws -> DecodedDataBundle {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let bundle = try? isoDecoder.decode(MacSSHDataBundle.self, from: data) {
            return DecodedDataBundle(
                schemaVersion: bundle.schemaVersion,
                connections: bundle.connections,
                snippets: bundle.snippets
            )
        }

        let defaultDecoder = JSONDecoder()
        if let bundle = try? defaultDecoder.decode(MacSSHDataBundle.self, from: data) {
            return DecodedDataBundle(
                schemaVersion: bundle.schemaVersion,
                connections: bundle.connections,
                snippets: bundle.snippets
            )
        }

        if let legacyConnections = try? defaultDecoder.decode([SSHConnection].self, from: data) {
            return DecodedDataBundle(
                schemaVersion: 1,
                connections: legacyConnections,
                snippets: nil
            )
        }

        if let legacyISOConnections = try? isoDecoder.decode([SSHConnection].self, from: data) {
            return DecodedDataBundle(
                schemaVersion: 1,
                connections: legacyISOConnections,
                snippets: nil
            )
        }

        throw NSError(
            domain: "MacSSH",
            code: -1,
            userInfo: [
                NSLocalizedDescriptionKey: String(localized: "The file is not a valid MacSSH backup or connections JSON file.")
            ]
        )
    }

    @discardableResult
    static func export(_ bundle: MacSSHDataBundle, to url: URL) -> Bool {
        do {
            let data = try encode(bundle)
            try ConnectionsStore.writeSecureAtomically(data, to: url, directoryPermissions: nil)
            return true
        } catch {
            bundleLog.error("Failed to export data bundle: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    static func `import`(from url: URL) -> DecodedDataBundle? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try decode(data)
        } catch {
            bundleLog.error("Failed to decode imported bundle: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
