import Darwin
import Foundation
import MachO

public enum DaemonProtocol {
    public static let version: UInt32 = 1
    public static let maxFrameByteCount: Int = 2 * 1024 * 1024
    public static let maxReplayByteCount: Int = 256 * 1024
    public static let maxPendingInputByteCount: Int = 256 * 1024
    public static let maxSessions: Int = 64
    public static let maxConcurrentClients: Int = 128
    public static let maxAttributeCount: Int = 32
    public static let maxAttributeKeyByteCount: Int = 128
    public static let maxAttributeValueByteCount: Int = 1024
    public static let maxCapturedTextByteCount: Int = 1_536 * 1024
    public static let defaultColumns: UInt16 = 80
    public static let defaultRows: UInt16 = 24
    public static let maximumColumns: UInt16 = 500
    public static let maximumRows: UInt16 = 300
    public static let idleShutdownSeconds: TimeInterval = 30.0
    public static let clientIdleTimeoutSeconds: TimeInterval = 30.0
    public static let clientWriteStallTimeoutSeconds: TimeInterval = 5.0
}

public enum DaemonFrameKind: UInt8, Sendable {
    case controlRequest = 1
    case controlResponse = 2
    case streamInput = 3
    case streamOutput = 4
    case streamResize = 5
    case streamSessionExit = 6
    case streamRedraw = 7
}

public struct DaemonSessionSummary: Codable, Sendable, Identifiable, Equatable {
    public var id: String { sessionKey }
    public var shortID: UInt64
    public var sessionKey: String
    public var title: String
    public var shellPID: Int32
    public var foregroundProcessName: String
    public var isForegroundShell: Bool
    public var columns: UInt16
    public var rows: UInt16
    public var isAttached: Bool
    public var currentDirectory: String?
    public var createdAt: Date
    public var attributes: [String: String]

    public init(
        shortID: UInt64,
        sessionKey: String,
        title: String,
        shellPID: Int32,
        foregroundProcessName: String,
        isForegroundShell: Bool,
        columns: UInt16,
        rows: UInt16,
        isAttached: Bool,
        currentDirectory: String?,
        createdAt: Date,
        attributes: [String: String] = [:]
    ) {
        self.shortID = shortID
        self.sessionKey = sessionKey
        self.title = title
        self.shellPID = shellPID
        self.foregroundProcessName = foregroundProcessName
        self.isForegroundShell = isForegroundShell
        self.columns = columns
        self.rows = rows
        self.isAttached = isAttached
        self.currentDirectory = currentDirectory
        self.createdAt = createdAt
        self.attributes = attributes
    }
}

public enum DaemonControlRequest: Codable, Sendable {
    case ping
    case openOrAttach(
        sessionKey: String?,
        title: String?,
        command: [String]?,
        shell: String?,
        workingDirectory: String?,
        environment: [String: String]?,
        columns: UInt16,
        rows: UInt16,
        attributes: [String: String]?,
        attachStream: Bool,
        historyTabID: UUID? = nil,
        historyLineLimit: Int? = nil
    )
    case listSessions
    case captureSession(target: String, full: Bool, lastCommandOnly: Bool)
    case sendInput(target: String, data: Data)
    case closeSession(target: String, exactMatchOnly: Bool = false)
    case detachSession(target: String, exactMatchOnly: Bool = false)
    case setAttributes(target: String, attributes: [String: String], exactMatchOnly: Bool = false)
    case shutdown
}

public struct DaemonBinaryIdentity: Codable, Sendable, Equatable {
    public var executablePath: String
    public var fileSize: Int64
    public var modificationTimeSeconds: Int64
    public var modificationTimeNanoseconds: Int64
    public var inode: UInt64
    public var device: Int32

    public init(
        executablePath: String,
        fileSize: Int64,
        modificationTimeSeconds: Int64,
        modificationTimeNanoseconds: Int64,
        inode: UInt64,
        device: Int32
    ) {
        self.executablePath = executablePath
        self.fileSize = fileSize
        self.modificationTimeSeconds = modificationTimeSeconds
        self.modificationTimeNanoseconds = modificationTimeNanoseconds
        self.inode = inode
        self.device = device
    }
}

public struct DaemonRequest: Codable, Sendable {
    public var authToken: String?
    public var control: DaemonControlRequest

    public init(control: DaemonControlRequest, authToken: String? = nil) {
        self.control = control
        self.authToken = authToken
    }
}

public enum DaemonControlResponse: Codable, Sendable {
    case pong(version: UInt32, pid: Int32, activeSessionCount: Int, binaryIdentity: DaemonBinaryIdentity? = nil)
    case openedOrAttached(summary: DaemonSessionSummary, replayData: Data, wasCreated: Bool? = nil)
    case sessionList([DaemonSessionSummary])
    case captured(summary: DaemonSessionSummary, text: String)
    case ok
    case error(code: String, message: String)
}

public enum DaemonPaths {
    public static var runDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["MACSSH_RUN_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let home = NSHomeDirectory()
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/MacSSH/run", isDirectory: true)
    }

    public static var socketPath: String {
        runDirectory.appendingPathComponent("macsshd.sock").path
    }

    public static var lockPath: String {
        runDirectory.appendingPathComponent("macsshd.lock").path
    }

    public static var tokenPath: String {
        runDirectory.appendingPathComponent("macsshd.token").path
    }

    public static var logPath: String {
        runDirectory.appendingPathComponent("macsshd.log").path
    }

    public static func loadAuthToken() -> String? {
        let path = tokenPath
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == geteuid() else {
            return nil
        }

        var buf = [UInt8](repeating: 0, count: 256)
        var total = 0
        while total < buf.count {
            let n = buf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.read(fd, base.advanced(by: total), raw.count - total)
            }
            if n > 0 {
                total += n
                continue
            }
            if n < 0 && errno == EINTR {
                continue
            }
            break
        }
        guard total > 0, let str = String(bytes: buf[0..<total], encoding: .utf8) else {
            return nil
        }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func ensureRunDirectory() throws {
        let fm = FileManager.default
        let dir = runDirectory
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }

        let dirFD = Darwin.open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else {
            throw DaemonWireError.daemonError(
                code: "INVALID_RUN_DIR",
                message: "Run directory at \(dir.path) is invalid or a symlink: \(String(cString: strerror(errno)))"
            )
        }
        defer { Darwin.close(dirFD) }

        var st = stat()
        guard fstat(dirFD, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR,
              st.st_uid == geteuid() else {
            throw DaemonWireError.daemonError(
                code: "INVALID_RUN_DIR",
                message: "Run directory at \(dir.path) must be a directory owned by the current user."
            )
        }

        if (st.st_mode & 0o777) != 0o700 {
            _ = fchmod(dirFD, 0o700)
        }
    }

    /// Resolves the path to a sibling executable (`macsshd` or `macssh-cli`) located in the same
    /// directory as the current process executable or inside `MacSSH.app/Contents/MacOS/`.
    public static func resolveExecutable(named name: String) -> String? {
        let fm = FileManager.default
        if let mainExec = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let sibling = mainExec.deletingLastPathComponent().appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        // Fallback: use kernel-verified executable path via _NSGetExecutablePath + realpath
        // (never resolves bare argv[0] against CWD).
        if let execPath = currentProcessExecutablePath() {
            let realURL = URL(fileURLWithPath: execPath).resolvingSymlinksInPath()
            let sibling = realURL.deletingLastPathComponent().appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: sibling) {
                return sibling
            }
        }
        let standardAppPath = "/Applications/MacSSH.app/Contents/MacOS/\(name)"
        if fm.isExecutableFile(atPath: standardAppPath) {
            return standardAppPath
        }
        return nil
    }

    public static func canonicalPath(_ path: String) -> String {
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(path, &resolved) != nil {
            return decodeNullTerminatedCString(resolved)
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    public static func binaryIdentity(atPath path: String) -> DaemonBinaryIdentity? {
        let canonical = canonicalPath(path)
        var st = stat()
        guard Darwin.lstat(canonical, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return DaemonBinaryIdentity(
            executablePath: canonical,
            fileSize: Int64(st.st_size),
            modificationTimeSeconds: Int64(st.st_mtimespec.tv_sec),
            modificationTimeNanoseconds: Int64(st.st_mtimespec.tv_nsec),
            inode: UInt64(st.st_ino),
            device: Int32(st.st_dev)
        )
    }

    public static func currentBinaryIdentity() -> DaemonBinaryIdentity? {
        guard let execPath = currentProcessExecutablePath() else { return nil }
        return binaryIdentity(atPath: execPath)
    }

    public static func processExecutablePath(pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let path = decodeNullTerminatedCString(buffer)
        guard !path.isEmpty else { return nil }
        return canonicalPath(path)
    }

    public static func processName(pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let name = decodeNullTerminatedCString(buffer)
        return name.isEmpty ? nil : name
    }

    public static func evaluateBinaryMismatch(
        reportedIdentity: DaemonBinaryIdentity?,
        expectedIdentity: DaemonBinaryIdentity?,
        runningProcessPath: String?,
        expectedExecutablePath: String?
    ) -> Bool {
        if let expectedIdentity {
            if let reportedIdentity {
                return reportedIdentity != expectedIdentity
            }
            return true
        }
        if let runningProcessPath, let expectedExecutablePath {
            return canonicalPath(runningProcessPath) != canonicalPath(expectedExecutablePath)
        }
        return false
    }

    private static func currentProcessExecutablePath() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        guard size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(buffer, &resolved) != nil {
            return decodeNullTerminatedCString(resolved)
        }
        return decodeNullTerminatedCString(buffer)
    }

    private static func decodeNullTerminatedCString(_ buffer: [CChar]) -> String {
        let count = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
