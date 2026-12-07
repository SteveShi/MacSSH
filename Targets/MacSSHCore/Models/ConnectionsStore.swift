import Foundation
import Darwin
import os

private let storeLog = Logger(subsystem: "com.steveshi.macssh", category: "ConnectionsStore")

struct ConnectionsStore {
    /// Atomically writes `data` to `url` with `0o600` permissions from creation
    /// (zero world-readable TOCTOU window) and `0o700` on the parent directory if created.
    static func writeSecureAtomically(_ data: Data, to url: URL, directoryPermissions: Int? = 0o700) throws {
        let dirURL = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dirURL.path) {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            if let dirPermissions = directoryPermissions {
                try? FileManager.default.setAttributes([.posixPermissions: dirPermissions], ofItemAtPath: dirURL.path)
            }
        } else if let dirPermissions = directoryPermissions {
            try? FileManager.default.setAttributes([.posixPermissions: dirPermissions], ofItemAtPath: dirURL.path)
        }

        let tempURL = dirURL.appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var writeError: Error?
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < rawBuf.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    writeError = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    return
                }
                if written == 0 {
                    writeError = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
                    return
                }
                offset += written
            }
        }
        let closeRC = Darwin.close(fd)
        if let writeError {
            _ = Darwin.unlink(tempURL.path)
            throw writeError
        }
        if closeRC != 0 {
            _ = Darwin.unlink(tempURL.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if Darwin.rename(tempURL.path, url.path) != 0 {
            let err = errno
            _ = Darwin.unlink(tempURL.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
        }
    }

    static func load() -> [SSHConnection] {
        let url = storageURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            storeLog.error("Failed to read connections.json: \(error.localizedDescription, privacy: .public)")
            return []
        }
        guard let decoded = decodeOrNil(data) else {
            // Preserve the corrupt file before callers overwrite it on next save.
            let backupURL = url.deletingLastPathComponent()
                .appendingPathComponent("connections.corrupt.\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: url, to: backupURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
            storeLog.error("Backed up unreadable connections.json to \(backupURL.lastPathComponent, privacy: .public)")
            return []
        }
        return decoded
    }

    static func save(_ connections: [SSHConnection]) {
        let url = storageURL()
        do {
            let data = try JSONEncoder().encode(connections)
            try writeSecureAtomically(data, to: url, directoryPermissions: 0o700)
        } catch {
            storeLog.error("Failed to save connections: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    static func export(_ connections: [SSHConnection], to url: URL) -> Bool {
        do {
            let data = try JSONEncoder().encode(connections)
            try writeSecureAtomically(data, to: url, directoryPermissions: nil)
            return true
        } catch {
            storeLog.error("Failed to export connections: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    static func `import`(from url: URL) -> [SSHConnection]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decodeOrNil(data)
    }

    private static func decodeOrNil(_ data: Data) -> [SSHConnection]? {
        do {
            return try JSONDecoder().decode([SSHConnection].self, from: data)
        } catch {
            storeLog.error("Failed to decode connections: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func storageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appDir = base.appendingPathComponent("MacSSH", isDirectory: true)
        return appDir.appendingPathComponent("connections.json")
    }
}
