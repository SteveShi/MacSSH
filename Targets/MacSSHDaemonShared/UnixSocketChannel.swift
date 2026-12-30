import Darwin
import Dispatch
import Foundation

/// Reference-counted POSIX file descriptor wrapper ensuring `Darwin.close(fd)`
/// executes exactly once, strictly AFTER all `DispatchSource`s monitoring `fd`
/// have fired their cancel handlers (preventing Darwin kqueue FD-reuse races).
public final class ManagedFD: @unchecked Sendable {
    private let lock = NSLock()
    private var fd: Int32
    private var activeSources: Int = 0
    private var closeRequested: Bool = false

    public init(_ fd: Int32) {
        self.fd = fd
    }

    public var rawFD: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return closeRequested ? -1 : fd
    }

    public func retainSource() {
        lock.lock()
        activeSources += 1
        lock.unlock()
    }

    public func releaseSource() {
        var fdToClose: Int32 = -1
        lock.lock()
        if activeSources > 0 {
            activeSources -= 1
        }
        if closeRequested && activeSources == 0 && fd >= 0 {
            fdToClose = fd
            fd = -1
        }
        lock.unlock()
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
    }

    public func requestClose() {
        var fdToClose: Int32 = -1
        lock.lock()
        closeRequested = true
        if activeSources == 0 && fd >= 0 {
            fdToClose = fd
            fd = -1
        }
        lock.unlock()
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
    }

    deinit {
        if fd >= 0 {
            Darwin.close(fd)
        }
    }
}

/// Asynchronously reaps spawned child processes (`macsshd`, killed PTY children)
/// via `DispatchSourceProcess` without parking background threads or leaving zombies.
public final class ProcessReaper: @unchecked Sendable {
    public static let shared = ProcessReaper()

    private let queue = DispatchQueue(label: "com.steveshi.macssh.process-reaper", qos: .background)
    private var activeSources: [pid_t: DispatchSourceProcess] = [:]

    private init() {}

    public func reap(pid: pid_t) {
        guard pid > 0 else { return }
        queue.async { [self] in
            if Self.tryReapNonBlocking(pid: pid) {
                return
            }
            guard activeSources[pid] == nil else { return }

            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            activeSources[pid] = source

            var reaped = false
            source.setEventHandler { [weak self] in
                guard !reaped else { return }
                reaped = true
                if !Self.tryReapNonBlocking(pid: pid) {
                    var status: Int32 = 0
                    var rc: pid_t
                    repeat {
                        rc = waitpid(pid, &status, 0)
                    } while rc < 0 && errno == EINTR
                }
                self?.activeSources.removeValue(forKey: pid)
                source.cancel()
            }
            source.setCancelHandler { [weak self] in
                self?.activeSources.removeValue(forKey: pid)
            }
            source.resume()

            // Re-check after arming EVFILT_PROC to close any race if process already exited.
            if !reaped, Self.tryReapNonBlocking(pid: pid) {
                reaped = true
                activeSources.removeValue(forKey: pid)
                source.cancel()
            }
        }
    }

    @discardableResult
    private static func tryReapNonBlocking(pid: pid_t) -> Bool {
        var status: Int32 = 0
        var rc: pid_t
        repeat {
            rc = waitpid(pid, &status, WNOHANG)
        } while rc < 0 && errno == EINTR
        return rc == pid || (rc < 0 && errno == ECHILD)
    }
}

public enum DaemonWireError: Error, LocalizedError, Sendable {
    case socketCreationFailed(Int32)
    case connectionFailed(String)
    case frameTooLarge(Int)
    case invalidFrame
    case unexpectedEOF
    case ioError(Int32)
    case daemonError(code: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let code):
            return "Socket creation failed: \(String(cString: strerror(code)))"
        case .connectionFailed(let reason):
            return "Failed to connect to macsshd: \(reason)"
        case .frameTooLarge(let size):
            return "IPC frame size (\(size) bytes) exceeds limit."
        case .invalidFrame:
            return "Malformed IPC frame received."
        case .unexpectedEOF:
            return "Connection closed by peer."
        case .ioError(let code):
            return "Socket I/O error: \(String(cString: strerror(code)))"
        case .daemonError(_, let message):
            return message
        }
    }
}

/// Shared incremental frame decoder for streaming Unix socket readers.
public struct FrameReadBuffer: Sendable {
    public enum NextFrameResult: Sendable {
        case frame(kind: DaemonFrameKind, payload: Data)
        case incomplete
        case invalid
    }

    private var buffer = Data()
    private var offset = 0
    private let shrinkThreshold: Int

    public init(shrinkThreshold: Int = 128 * 1024) {
        self.shrinkThreshold = shrinkThreshold
    }

    public mutating func append(_ bytes: [UInt8], count: Int) {
        guard count > 0 else { return }
        buffer.append(bytes, count: count)
    }

    public mutating func nextFrame() -> NextFrameResult {
        guard (buffer.count - offset) >= 5 else {
            return .incomplete
        }
        let length: UInt32 = buffer.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian
        }
        let totalLength = Int(length)
        guard totalLength >= 1, totalLength <= DaemonProtocol.maxFrameByteCount else {
            return .invalid
        }
        let frameTotalBytes = 4 + totalLength
        guard (buffer.count - offset) >= frameTotalBytes else {
            return .incomplete
        }
        guard let kind = DaemonFrameKind(rawValue: buffer[offset + 4]) else {
            return .invalid
        }
        let payloadLength = totalLength - 1
        let payloadStart = offset + 5
        let frameEnd = offset + frameTotalBytes
        let payload = payloadLength > 0 ? buffer.subdata(in: payloadStart..<frameEnd) : Data()
        offset = frameEnd
        return .frame(kind: kind, payload: payload)
    }

    public mutating func compact() {
        if offset >= buffer.count {
            if buffer.count > shrinkThreshold {
                buffer = Data()
            } else {
                buffer.removeAll(keepingCapacity: true)
            }
            offset = 0
        } else if offset >= 65536 {
            buffer.removeSubrange(0..<offset)
            offset = 0
        }
    }

    public mutating func removeAll() {
        buffer.removeAll(keepingCapacity: false)
        offset = 0
    }
}

public struct NonBlockingByteQueue: Sendable {
    public enum WriteOutcome: Sendable, Equatable {
        case drained
        case wouldBlock
        case budgetReached
        case error(Int32)
    }

    private var chunks: [Data] = []
    private var headIndex: Int = 0
    private var headOffset: Int = 0
    public private(set) var byteCount: Int = 0

    public init() {}

    public var isEmpty: Bool { byteCount == 0 }

    public mutating func enqueue(_ data: Data) {
        guard !data.isEmpty else { return }
        chunks.append(data)
        byteCount += data.count
    }

    public mutating func removeAll() {
        chunks.removeAll(keepingCapacity: false)
        headIndex = 0
        headOffset = 0
        byteCount = 0
    }

    public mutating func flush(to fd: Int32, maxBytes: Int = Int.max) -> WriteOutcome {
        var writtenTotal = 0

        while headIndex < chunks.count && writtenTotal < maxBytes {
            let chunk = chunks[headIndex]
            let remainingInChunk = chunk.count - headOffset
            if remainingInChunk <= 0 {
                headIndex += 1
                headOffset = 0
                continue
            }

            let toWrite = min(remainingInChunk, maxBytes - writtenTotal)
            var writeResult: Int = 0
            var writeErrno: Int32 = 0

            chunk.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                while true {
                    let n = Darwin.write(fd, base.advanced(by: headOffset), toWrite)
                    if n < 0 && errno == EINTR {
                        continue
                    }
                    writeResult = n
                    writeErrno = errno
                    break
                }
            }

            if writeResult > 0 {
                writtenTotal += writeResult
                headOffset += writeResult
                byteCount -= writeResult
                if headOffset >= chunk.count {
                    headIndex += 1
                    headOffset = 0
                }
                continue
            }

            if writeResult < 0 && (writeErrno == EAGAIN || writeErrno == EWOULDBLOCK) {
                compactIfNeeded()
                return .wouldBlock
            }

            compactIfNeeded()
            return .error(writeResult == 0 ? EPIPE : writeErrno)
        }

        compactIfNeeded()
        return byteCount == 0 ? .drained : .budgetReached
    }

    private mutating func compactIfNeeded() {
        if headIndex >= chunks.count {
            chunks.removeAll(keepingCapacity: true)
            headIndex = 0
            headOffset = 0
        } else if headIndex >= 64 {
            chunks.removeFirst(headIndex)
            headIndex = 0
        }
    }
}

public enum UnixSocketWire {
    /// Encodes a framed packet (`[4-byte BE payload+1 length][1-byte kind][payload]`) into a single contiguous `Data`.
    public static func encodeFrame(kind: DaemonFrameKind, payload: Data = Data()) throws -> Data {
        let totalLength = payload.count + 1
        guard totalLength <= DaemonProtocol.maxFrameByteCount else {
            throw DaemonWireError.frameTooLarge(totalLength)
        }
        var frame = Data(capacity: 5 + payload.count)
        var len32 = UInt32(totalLength).bigEndian
        withUnsafeBytes(of: &len32) { frame.append(contentsOf: $0) }
        frame.append(kind.rawValue)
        if !payload.isEmpty {
            frame.append(payload)
        }
        return frame
    }

    /// Writes a framed packet (`[4-byte BE payload+1 length][1-byte kind][payload]`) to a blocking or non-blocking descriptor.
    public static func writeFrame(fd: Int32, kind: DaemonFrameKind, payload: Data = Data(), timeoutMs: Int32? = nil) throws {
        let frame = try encodeFrame(kind: kind, payload: payload)
        try frame.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            try writeAllRaw(fd: fd, base: base, count: rawBuffer.count, timeoutMs: timeoutMs)
        }
    }

    /// Reads a single framed packet from `fd`.
    public static func readFrame(fd: Int32, timeoutMs: Int32? = nil) throws -> (kind: DaemonFrameKind, payload: Data) {
        let header = try readExact(fd: fd, count: 5, timeoutMs: timeoutMs)
        let length: UInt32 = header.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self).bigEndian
        }
        let totalLength = Int(length)
        guard totalLength >= 1, totalLength <= DaemonProtocol.maxFrameByteCount else {
            throw DaemonWireError.frameTooLarge(totalLength)
        }
        guard let kind = DaemonFrameKind(rawValue: header[4]) else {
            throw DaemonWireError.invalidFrame
        }
        let payloadLength = totalLength - 1
        let payload = payloadLength > 0 ? try readExact(fd: fd, count: payloadLength, timeoutMs: timeoutMs) : Data()
        return (kind, payload)
    }

    public static func writeRequest(fd: Int32, _ request: DaemonRequest, timeoutMs: Int32? = nil) throws {
        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        try writeFrame(fd: fd, kind: .controlRequest, payload: data, timeoutMs: timeoutMs)
    }

    public static func writeControlRequest(
        fd: Int32,
        _ request: DaemonControlRequest,
        authToken: String? = nil,
        timeoutMs: Int32? = nil
    ) throws {
        let resolvedToken = authToken ?? DaemonPaths.loadAuthToken()
        let envelope = DaemonRequest(control: request, authToken: resolvedToken)
        try writeRequest(fd: fd, envelope, timeoutMs: timeoutMs)
    }

    public static func decodeRequest(_ data: Data) throws -> DaemonRequest {
        let decoder = JSONDecoder()
        return try decoder.decode(DaemonRequest.self, from: data)
    }

    public static func decodeControlResponse(_ data: Data) throws -> DaemonControlResponse {
        let decoder = JSONDecoder()
        return try decoder.decode(DaemonControlResponse.self, from: data)
    }

    public static func encodeResizePayload(columns: UInt16, rows: UInt16, widthPx: UInt16 = 0, heightPx: UInt16 = 0) -> Data {
        var bytes = [UInt8](repeating: 0, count: 8)
        let c = columns.bigEndian
        let r = rows.bigEndian
        let w = widthPx.bigEndian
        let h = heightPx.bigEndian
        withUnsafeBytes(of: c) { bytes[0] = $0[0]; bytes[1] = $0[1] }
        withUnsafeBytes(of: r) { bytes[2] = $0[0]; bytes[3] = $0[1] }
        withUnsafeBytes(of: w) { bytes[4] = $0[0]; bytes[5] = $0[1] }
        withUnsafeBytes(of: h) { bytes[6] = $0[0]; bytes[7] = $0[1] }
        return Data(bytes)
    }

    public static func decodeResizePayload(_ data: Data) -> (columns: UInt16, rows: UInt16, widthPx: UInt16, heightPx: UInt16)? {
        guard data.count >= 4 else { return nil }
        return data.withUnsafeBytes { raw in
            let cols = raw.loadUnaligned(fromByteOffset: 0, as: UInt16.self).bigEndian
            let rows = raw.loadUnaligned(fromByteOffset: 2, as: UInt16.self).bigEndian
            let widthPx = data.count >= 8 ? raw.loadUnaligned(fromByteOffset: 4, as: UInt16.self).bigEndian : 0
            let heightPx = data.count >= 8 ? raw.loadUnaligned(fromByteOffset: 6, as: UInt16.self).bigEndian : 0
            return (cols, rows, widthPx, heightPx)
        }
    }

    public static func encodeExitPayload(exitCode: Int32) -> Data {
        var codeBE = exitCode.bigEndian
        return Data(bytes: &codeBE, count: 4)
    }

    public static func decodeExitPayload(_ data: Data) -> Int32 {
        guard data.count >= 4 else { return 0 }
        return data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: 0, as: Int32.self).bigEndian
        }
    }

    // MARK: - Low-level POSIX Socket Helpers

    public static func writeAll(fd: Int32, bytes: [UInt8], timeoutMs: Int32? = nil) throws {
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            try writeAllRaw(fd: fd, base: base, count: raw.count, timeoutMs: timeoutMs)
        }
    }

    public static func writeAllRaw(fd: Int32, base: UnsafeRawPointer, count: Int, timeoutMs: Int32? = nil) throws {
        let deadlineNs: UInt64? = timeoutMs.map { ms in
            DispatchTime.now().uptimeNanoseconds &+ UInt64(max(0, ms)) * 1_000_000
        }
        var offset = 0
        while offset < count {
            if let deadlineNs {
                try waitPoll(fd: fd, events: Int16(POLLOUT), deadlineNs: deadlineNs)
            }
            let n = Darwin.write(fd, base.advanced(by: offset), count - offset)
            if n > 0 {
                offset += n
                continue
            }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    if let deadlineNs {
                        try waitPoll(fd: fd, events: Int16(POLLOUT), deadlineNs: deadlineNs)
                    } else {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        _ = Darwin.poll(&pfd, 1, 100)
                    }
                    continue
                }
                throw DaemonWireError.ioError(errno)
            }
            throw DaemonWireError.unexpectedEOF
        }
    }

    public static func readExact(fd: Int32, count: Int, timeoutMs: Int32? = nil) throws -> Data {
        let deadlineNs: UInt64? = timeoutMs.map { ms in
            DispatchTime.now().uptimeNanoseconds &+ UInt64(max(0, ms)) * 1_000_000
        }
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < count {
                if let deadlineNs {
                    try waitPoll(fd: fd, events: Int16(POLLIN), deadlineNs: deadlineNs)
                }
                let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if n > 0 {
                    offset += n
                    continue
                }
                if n == 0 {
                    throw DaemonWireError.unexpectedEOF
                }
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    if let deadlineNs {
                        try waitPoll(fd: fd, events: Int16(POLLIN), deadlineNs: deadlineNs)
                    } else {
                        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                        _ = Darwin.poll(&pfd, 1, 100)
                    }
                    continue
                }
                throw DaemonWireError.ioError(errno)
            }
        }
        return data
    }

    private static func waitPoll(fd: Int32, events: Int16, deadlineNs: UInt64) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadlineNs {
                throw DaemonWireError.ioError(ETIMEDOUT)
            }
            let remainingNs = deadlineNs - now
            let waitMs = max(1, min(100, Int32(remainingNs / 1_000_000)))
            var pfd = pollfd(fd: fd, events: events, revents: 0)
            let rc = Darwin.poll(&pfd, 1, waitMs)
            if rc > 0 {
                if (pfd.revents & Int16(POLLNVAL)) != 0 {
                    throw DaemonWireError.ioError(EBADF)
                }
                return
            }
            if rc < 0 && errno != EINTR {
                throw DaemonWireError.ioError(errno)
            }
        }
    }

    /// Verifies that the peer on a connected `AF_UNIX` socket has the same effective UID as the current process.
    public static func verifyPeerSameUser(fd: Int32) -> Bool {
        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(fd, &euid, &egid) == 0 else {
            return false
        }
        return euid == geteuid()
    }

    /// Connects to `DaemonPaths.socketPath`. If `autostart` is true and the daemon is not running,
    /// spawns `macsshd` in a new session (`POSIX_SPAWN_SETSID`) and retries connection.
    public static func connectToDaemon(autostart: Bool = true) throws -> Int32 {
        if let fd = try tryConnectOnce() {
            return fd
        }
        guard autostart else {
            throw DaemonWireError.connectionFailed("macsshd is not running")
        }
        try spawnDaemonProcess()
        // Wait up to ~3 seconds with fast initial backoff (10ms -> 25ms -> 50ms) so cold starts connect immediately.
        let retryDelaysUs: [useconds_t] =
            Array(repeating: 10_000, count: 15) +
            Array(repeating: 25_000, count: 15) +
            Array(repeating: 50_000, count: 50)
        for delayUs in retryDelaysUs {
            usleep(delayUs)
            if let fd = try tryConnectOnce() {
                return fd
            }
        }
        throw DaemonWireError.connectionFailed("Timed out waiting for macsshd to start")
    }

    public static func sendOneShotRequest(_ request: DaemonControlRequest, autostart: Bool = true) throws -> DaemonControlResponse {
        let fd = try connectToDaemon(autostart: autostart)
        defer { Darwin.close(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        // Reload auth token AFTER connectToDaemon succeeds so auto-started daemon's fresh token is used.
        let token = DaemonPaths.loadAuthToken()
        try writeControlRequest(fd: fd, request, authToken: token, timeoutMs: 5000)
        let (kind, payload) = try readFrame(fd: fd, timeoutMs: 5000)
        guard kind == .controlResponse else {
            throw DaemonWireError.invalidFrame
        }
        let response = try decodeControlResponse(payload)
        if case .error(let code, let message) = response {
            throw DaemonWireError.daemonError(code: code, message: message)
        }
        return response
    }

    public static func shutdownDaemonIfRunning(knownPID: Int32? = nil, timeoutSeconds: TimeInterval = 3.0) throws {
        let pid: Int32
        if let knownPID {
            pid = knownPID
        } else {
            guard let response = try? sendOneShotRequest(.ping, autostart: false),
                  case .pong(_, let resolvedPID, _, _) = response else {
                return
            }
            pid = resolvedPID
        }

        _ = try? sendOneShotRequest(.shutdown, autostart: false)

        let start = Date()
        let gracefulDeadline = start.addingTimeInterval(0.6)
        let termDeadline = start.addingTimeInterval(timeoutSeconds)

        func isExited() throws -> Bool {
            let procGone = Darwin.kill(pid, 0) != 0 && errno == ESRCH
            guard procGone else { return false }
            if let fd = try tryConnectOnce() {
                Darwin.close(fd)
                return false
            }
            return true
        }

        func isVerifiedMacSSHD() -> Bool {
            if let execPath = DaemonPaths.processExecutablePath(pid: pid),
               URL(fileURLWithPath: execPath).lastPathComponent == "macsshd" {
                return true
            }
            return DaemonPaths.processName(pid: pid) == "macsshd"
        }

        while Date() < gracefulDeadline {
            if try isExited() { return }
            usleep(50_000)
        }

        if try isExited() { return }
        guard isVerifiedMacSSHD() else { return }
        _ = Darwin.kill(pid, SIGTERM)

        while Date() < termDeadline {
            if try isExited() { return }
            guard isVerifiedMacSSHD() else { return }
            usleep(50_000)
        }

        if try isExited() { return }
        guard isVerifiedMacSSHD() else { return }
        _ = Darwin.kill(pid, SIGKILL)

        let killDeadline = Date().addingTimeInterval(1.0)
        while Date() < killDeadline {
            if try isExited() { return }
            usleep(50_000)
        }

        if try isExited() { return }
        throw DaemonWireError.daemonError(
            code: "SHUTDOWN_TIMEOUT",
            message: "Timed out waiting for macsshd (PID \(pid)) to exit."
        )
    }

    private static func tryConnectOnce() throws -> Int32? {
        let path = DaemonPaths.socketPath
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            throw DaemonWireError.daemonError(
                code: "PATH_TOO_LONG",
                message: "Socket path exceeds sun_path maximum length (\(maxLen))."
            )
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { sunPathPtr in
            let rawPtr = UnsafeMutableRawPointer(sunPathPtr).assumingMemoryBound(to: CChar.self)
            for (i, byte) in pathBytes.enumerated() {
                rawPtr[i] = byte
            }
        }
        let sockLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, sockLen)
            }
        }
        guard connectResult == 0 else {
            Darwin.close(fd)
            return nil
        }
        guard verifyPeerSameUser(fd: fd) else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func spawnDaemonProcess() throws {
        guard let daemonPath = DaemonPaths.resolveExecutable(named: "macsshd") else {
            throw DaemonWireError.connectionFailed("Could not locate macsshd executable")
        }
        try DaemonPaths.ensureRunDirectory()

        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)

        var openedLogFD: Int32 = -1
        let candidateLogFD = Darwin.open(
            DaemonPaths.logPath,
            O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC,
            0o600
        )
        if candidateLogFD >= 0 {
            var st = stat()
            if fstat(candidateLogFD, &st) == 0,
               (st.st_mode & S_IFMT) == S_IFREG,
               st.st_uid == geteuid() {
                openedLogFD = candidateLogFD
            } else {
                Darwin.close(candidateLogFD)
            }
        }
        defer {
            if openedLogFD >= 0 {
                Darwin.close(openedLogFD)
            }
        }

        if openedLogFD >= 3 {
            posix_spawn_file_actions_adddup2(&fileActions, openedLogFD, STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&fileActions, openedLogFD, STDERR_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }

        let cPath = strdup(daemonPath)
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]

        let envDict = ProcessInfo.processInfo.environment
        let envStrings = envDict.map { "\($0.key)=\($0.value)" }
        var envp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        envp.append(nil)
        defer {
            for ptr in envp where ptr != nil {
                free(ptr)
            }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, daemonPath, &fileActions, &attr, &argv, &envp)
        guard rc == 0 else {
            throw DaemonWireError.connectionFailed("posix_spawn failed with code \(rc)")
        }
        ProcessReaper.shared.reap(pid: pid)
    }
}
