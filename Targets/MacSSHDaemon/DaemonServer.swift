import Darwin
import Dispatch
import Foundation
import Security

#if canImport(MacSSHDaemonShared)
import MacSSHDaemonShared
#endif

/// Main server for `macsshd`. Manages the Unix domain socket listener, lock file,
/// incoming client connections, and routing of control requests and streaming bridge frames.
final class DaemonServer: @unchecked Sendable {
    let registry: SessionRegistry

    private var lockFD: Int32 = -1
    private var serverFDBox: ManagedFD?
    private var listenerSource: DispatchSourceRead?
    private var sigintSource: DispatchSourceSignal?
    private var sigtermSource: DispatchSourceSignal?
    private var clients: [UUID: ClientConnection] = [:]
    private var isStopping = false
    private(set) var authToken: String = ""

    init() {
        self.registry = SessionRegistry()
        self.registry.shutdownHandler = { [weak self] in
            self?.stopAndExit()
        }
    }

    func verifyAuthToken(_ candidate: String?) -> Bool {
        guard let candidate else { return false }
        let expectedBytes = Array(authToken.utf8)
        let candidateBytes = Array(candidate.utf8)
        guard expectedBytes.count == candidateBytes.count, !expectedBytes.isEmpty else {
            return false
        }
        var diff: UInt8 = 0
        for i in 0..<expectedBytes.count {
            diff |= expectedBytes[i] ^ candidateBytes[i]
        }
        return diff == 0
    }

    func start() throws {
        // 1. Ensure run directory exists with 0700 permissions and valid ownership (no symlink).
        try DaemonPaths.ensureRunDirectory()

        // 2. Acquire exclusive lock on macsshd.lock with O_CLOEXEC and O_NOFOLLOW.
        let lockPath = DaemonPaths.lockPath
        let lfd = Darwin.open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lfd >= 0 else {
            throw DaemonWireError.daemonError(
                code: "LOCK_FAILED",
                message: "Failed to open lock file at \(lockPath): \(String(cString: strerror(errno)))"
            )
        }
        var lockStat = stat()
        guard fstat(lfd, &lockStat) == 0,
              (lockStat.st_mode & S_IFMT) == S_IFREG,
              lockStat.st_uid == geteuid() else {
            Darwin.close(lfd)
            throw DaemonWireError.daemonError(
                code: "LOCK_FAILED",
                message: "Lock file at \(lockPath) is not a regular file owned by the current user."
            )
        }
        guard flock(lfd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(lfd)
            throw DaemonWireError.daemonError(
                code: "ALREADY_RUNNING",
                message: "Another instance of macsshd is already running."
            )
        }
        self.lockFD = lfd

        // 3. Generate per-launch cryptographically random auth token and publish atomically (0600)
        // BEFORE binding/listening on macsshd.sock so connecting clients always observe the fresh token.
        let token = try Self.generateRandomAuthToken()
        try Self.writeAuthTokenAtomically(token, to: DaemonPaths.tokenPath)
        self.authToken = token

        // 4. Remove any stale socket file
        let socketPath = DaemonPaths.socketPath
        _ = Darwin.unlink(socketPath)

        // 5. Create, bind, and listen on AF_UNIX socket
        let sfd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sfd >= 0 else {
            throw DaemonWireError.socketCreationFailed(errno)
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(sfd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(sfd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(sfd, F_SETFL, O_NONBLOCK)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8CString)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(sfd)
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
        let oldUmask = Darwin.umask(0o177)
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sfd, sockPtr, sockLen)
            }
        }
        let bindErrno = errno
        _ = Darwin.umask(oldUmask)

        guard bindResult == 0 else {
            Darwin.close(sfd)
            throw DaemonWireError.daemonError(
                code: "BIND_FAILED",
                message: "Failed to bind Unix socket at \(socketPath): \(String(cString: strerror(bindErrno)))"
            )
        }

        _ = Darwin.chmod(socketPath, 0o600)

        guard Darwin.listen(sfd, 128) == 0 else {
            let err = errno
            Darwin.close(sfd)
            throw DaemonWireError.daemonError(
                code: "LISTEN_FAILED",
                message: "Failed to listen on Unix socket: \(String(cString: strerror(err)))"
            )
        }

        let fdBox = ManagedFD(sfd)
        self.serverFDBox = fdBox

        // 6. Configure signal sources and listener BEFORE resuming any source so there is
        // zero startup race between the main thread and registry.queue.
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)

        let iSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: registry.queue)
        iSource.setEventHandler { [weak self] in
            self?.stopAndExit()
        }

        let tSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: registry.queue)
        tSource.setEventHandler { [weak self] in
            self?.stopAndExit()
        }

        fdBox.retainSource()
        let lSource = DispatchSource.makeReadSource(fileDescriptor: sfd, queue: registry.queue)
        lSource.setEventHandler { [weak self] in
            self?.acceptIncomingClients()
        }
        lSource.setCancelHandler {
            fdBox.releaseSource()
        }

        registry.queue.sync {
            self.sigintSource = iSource
            self.sigtermSource = tSource
            self.listenerSource = lSource
            self.registry.checkIdleShutdown()
            iSource.resume()
            tSource.resume()
            lSource.resume()
        }
    }

    func stopAndExit() {
        guard !isStopping else { return }
        isStopping = true

        listenerSource?.cancel()
        listenerSource = nil

        sigintSource?.cancel()
        sigintSource = nil

        sigtermSource?.cancel()
        sigtermSource = nil

        for client in Array(clients.values) {
            client.closeConnection()
        }
        clients.removeAll()

        registry.terminateAll()

        serverFDBox?.requestClose()
        serverFDBox = nil

        _ = Darwin.unlink(DaemonPaths.socketPath)
        _ = Darwin.unlink(DaemonPaths.tokenPath)

        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            Darwin.close(lockFD)
            lockFD = -1
        }

        Darwin.exit(0)
    }

    func removeClient(id: UUID) {
        clients.removeValue(forKey: id)
    }

    private func acceptIncomingClients() {
        guard let serverFD = serverFDBox?.rawFD, serverFD >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(serverFD, sockPtr, &addrLen)
                }
            }

            if clientFD < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                break
            }

            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            _ = fcntl(clientFD, F_SETFL, O_NONBLOCK)

            guard clients.count < DaemonProtocol.maxConcurrentClients else {
                Darwin.close(clientFD)
                continue
            }

            guard UnixSocketWire.verifyPeerSameUser(fd: clientFD) else {
                Darwin.close(clientFD)
                continue
            }

            let connection = ClientConnection(
                fd: clientFD,
                server: self,
                registry: registry,
                queue: registry.queue
            )
            clients[connection.id] = connection
            connection.start()
        }
    }

    private static func generateRandomAuthToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw DaemonWireError.daemonError(
                code: "TOKEN_GEN_FAILED",
                message: "SecRandomCopyBytes failed with status \(status)."
            )
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func writeAuthTokenAtomically(_ token: String, to path: String) throws {
        let dirPath = (path as NSString).deletingLastPathComponent
        let tmpPath = (dirPath as NSString).appendingPathComponent(".macsshd.token.tmp.\(getpid()).\(UUID().uuidString)")
        let fd = Darwin.open(tmpPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw DaemonWireError.daemonError(
                code: "TOKEN_WRITE_FAILED",
                message: "Failed to create temporary auth token file: \(String(cString: strerror(errno)))"
            )
        }

        let tokenBytes = Array(token.utf8)
        var writeErr: Int32 = 0
        tokenBytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 {
                    offset += n
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                writeErr = n == 0 ? EIO : errno
                break
            }
        }

        let closeRC = Darwin.close(fd)
        if writeErr != 0 || closeRC != 0 {
            _ = Darwin.unlink(tmpPath)
            let code = writeErr != 0 ? writeErr : errno
            throw DaemonWireError.daemonError(
                code: "TOKEN_WRITE_FAILED",
                message: "Failed to write auth token file: \(String(cString: strerror(code)))"
            )
        }

        if Darwin.rename(tmpPath, path) != 0 {
            let err = errno
            _ = Darwin.unlink(tmpPath)
            throw DaemonWireError.daemonError(
                code: "TOKEN_WRITE_FAILED",
                message: "Failed to atomically install auth token file: \(String(cString: strerror(err)))"
            )
        }
    }
}

/// Represents an individual Unix socket connection from `macssh-cli` or `MacSSH.app`.
/// Handles reading framed packets, executing control requests, and bridging interactive streaming I/O.
final class ClientConnection: SessionClientBridge, @unchecked Sendable {
    private static let outputHighWaterMark = 512 * 1024
    private static let outputLowWaterMark = 128 * 1024
    private static let outputHardLimit = 4 * 1024 * 1024
    private static let readBufferShrinkThreshold = 128 * 1024

    let id = UUID()
    private let fdBox: ManagedFD
    unowned let server: DaemonServer
    let registry: SessionRegistry
    let queue: DispatchQueue

    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var isWriteSourceSuspended = false
    private var idleTimer: DispatchSourceTimer?
    private var writeStallTimer: DispatchSourceTimer?
    private var readTempBuffer = [UInt8](repeating: 0, count: 65536)
    private var readBuffer = Data()
    private var readOffset = 0
    private var outputQueue = NonBlockingByteQueue()
    private var isClosed = false
    private var isAuthenticated = false
    private var shouldCloseAfterFlush = false
    private(set) var isOutputBackpressured = false
    private(set) var attachedSessionKey: String?

    init(
        fd: Int32,
        server: DaemonServer,
        registry: SessionRegistry,
        queue: DispatchQueue
    ) {
        self.fdBox = ManagedFD(fd)
        self.server = server
        self.registry = registry
        self.queue = queue
    }

    func start() {
        let fd = fdBox.rawFD
        guard fd >= 0 else { return }
        registry.incrementActiveClients()

        let box = fdBox
        box.retainSource()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.handleReadable()
        }
        source.setCancelHandler {
            box.releaseSource()
        }
        self.readSource = source
        source.resume()

        armIdleTimer()
    }

    func closeConnection() {
        guard !isClosed else { return }
        isClosed = true
        shouldCloseAfterFlush = false

        cancelIdleTimer()
        cancelWriteStallTimer()

        readSource?.cancel()
        readSource = nil

        if let wSource = writeSource {
            if isWriteSourceSuspended {
                wSource.resume()
                isWriteSourceSuspended = false
            }
            wSource.cancel()
            writeSource = nil
        }

        outputQueue.removeAll()
        readBuffer.removeAll(keepingCapacity: false)
        readOffset = 0
        isOutputBackpressured = false

        if let sessionKey = attachedSessionKey {
            attachedSessionKey = nil
            registry.detachClient(id: id, from: sessionKey)
        }

        // Close socket strictly after readSource & writeSource cancel handlers complete.
        fdBox.requestClose()
        registry.decrementActiveClients()
        server.removeClient(id: id)
    }

    // MARK: - Timers (Idle & Write-Stall Watchdog)

    private func armIdleTimer() {
        guard !isClosed, attachedSessionKey == nil else { return }
        cancelIdleTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + DaemonProtocol.clientIdleTimeoutSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed, self.attachedSessionKey == nil else { return }
            self.closeConnection()
        }
        self.idleTimer = timer
        timer.resume()
    }

    private func cancelIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func armOrResetWriteStallTimer() {
        guard !isClosed else { return }
        if let timer = writeStallTimer {
            timer.schedule(deadline: .now() + DaemonProtocol.clientWriteStallTimeoutSeconds)
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + DaemonProtocol.clientWriteStallTimeoutSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed, self.isOutputBackpressured else { return }
            // Wedged client made zero write progress while backpressured: evict so PTY resumes.
            self.closeConnection()
        }
        self.writeStallTimer = timer
        timer.resume()
    }

    private func cancelWriteStallTimer() {
        writeStallTimer?.cancel()
        writeStallTimer = nil
    }

    // MARK: - SessionClientBridge

    func sendOutput(data: Data) {
        guard !isClosed, !data.isEmpty else { return }
        enqueueFrame(kind: .streamOutput, payload: data)
    }

    func sendSessionExit(exitCode: Int32) {
        guard !isClosed else { return }
        attachedSessionKey = nil
        let payload = UnixSocketWire.encodeExitPayload(exitCode: exitCode)
        enqueueFrame(kind: .streamSessionExit, payload: payload, closeAfterFlush: true)
    }

    func detachBridge() {
        closeConnection()
    }

    // MARK: - Non-Blocking Write Queue

    private func enqueueFrame(kind: DaemonFrameKind, payload: Data, closeAfterFlush: Bool = false) {
        let fd = fdBox.rawFD
        guard !isClosed, fd >= 0 else { return }
        guard let frame = try? UnixSocketWire.encodeFrame(kind: kind, payload: payload) else {
            closeConnection()
            return
        }
        guard outputQueue.byteCount + frame.count <= Self.outputHardLimit else {
            closeConnection()
            return
        }

        if closeAfterFlush {
            shouldCloseAfterFlush = true
        }

        if outputQueue.isEmpty {
            var written = 0
            var writeErrno: Int32 = 0
            let total = frame.count
            var fatalError = false

            frame.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                while written < total {
                    let n = Darwin.write(fd, base.advanced(by: written), total - written)
                    if n > 0 {
                        written += n
                        continue
                    }
                    if n < 0 && errno == EINTR {
                        continue
                    }
                    if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                        break
                    }
                    writeErrno = errno
                    fatalError = true
                    break
                }
            }

            if fatalError || (written == 0 && writeErrno != 0 && writeErrno != EAGAIN && writeErrno != EWOULDBLOCK) {
                closeConnection()
                return
            }

            if written < total {
                outputQueue.enqueue(frame.subdata(in: written..<total))
            }
        } else {
            outputQueue.enqueue(frame)
        }

        if outputQueue.byteCount >= Self.outputHighWaterMark {
            let becameBackpressured = !isOutputBackpressured
            isOutputBackpressured = true
            if becameBackpressured || writeStallTimer == nil {
                armOrResetWriteStallTimer()
            }
        }

        if !outputQueue.isEmpty {
            armWriteSourceIfNeeded()
        } else if shouldCloseAfterFlush {
            closeConnection()
        }
    }

    private func armWriteSourceIfNeeded() {
        let fd = fdBox.rawFD
        guard !isClosed, fd >= 0 else { return }
        if let source = writeSource {
            if isWriteSourceSuspended {
                isWriteSourceSuspended = false
                source.resume()
            }
            return
        }
        let box = fdBox
        box.retainSource()
        let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.handleWritable()
        }
        source.setCancelHandler {
            box.releaseSource()
        }
        self.writeSource = source
        self.isWriteSourceSuspended = false
        source.resume()
    }

    private func disarmWriteSource() {
        guard let source = writeSource, !isWriteSourceSuspended else { return }
        isWriteSourceSuspended = true
        source.suspend()
    }

    private func handleWritable() {
        let fd = fdBox.rawFD
        guard !isClosed, fd >= 0 else { return }
        if outputQueue.isEmpty {
            disarmWriteSource()
            cancelWriteStallTimer()
            if shouldCloseAfterFlush {
                closeConnection()
            }
            return
        }

        let beforeBytes = outputQueue.byteCount
        switch outputQueue.flush(to: fd, maxBytes: 256 * 1024) {
        case .error:
            closeConnection()
            return
        case .drained, .wouldBlock, .budgetReached:
            break
        }

        let madeProgress = outputQueue.byteCount < beforeBytes

        if isOutputBackpressured && outputQueue.byteCount <= Self.outputLowWaterMark {
            isOutputBackpressured = false
            cancelWriteStallTimer()
            if let key = attachedSessionKey {
                registry.updateReadFlowControl(for: key)
            }
        } else if isOutputBackpressured && madeProgress {
            armOrResetWriteStallTimer()
        }

        if outputQueue.isEmpty {
            disarmWriteSource()
            cancelWriteStallTimer()
            if shouldCloseAfterFlush {
                closeConnection()
            }
        }
    }

    // MARK: - Framing & Dispatch

    private func handleReadable() {
        let fd = fdBox.rawFD
        guard !isClosed, fd >= 0 else { return }
        var bytesReadThisTurn = 0
        let maxReadPerTurn = 256 * 1024

        while bytesReadThisTurn < maxReadPerTurn {
            let chunkLimit = min(readTempBuffer.count, maxReadPerTurn - bytesReadThisTurn)
            let n = Darwin.read(fd, &readTempBuffer, chunkLimit)
            if n > 0 {
                bytesReadThisTurn += n
                readBuffer.append(readTempBuffer, count: n)
                continue
            }
            if n == 0 {
                processFrames()
                if !isClosed {
                    closeConnection()
                }
                return
            }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { break }
            closeConnection()
            return
        }

        processFrames()
    }

    private func processFrames() {
        while (readBuffer.count - readOffset) >= 5 {
            let length: UInt32 = readBuffer.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: readOffset, as: UInt32.self).bigEndian
            }
            let totalLength = Int(length)
            guard totalLength >= 1, totalLength <= DaemonProtocol.maxFrameByteCount else {
                closeConnection()
                return
            }
            let frameTotalBytes = 4 + totalLength
            if (readBuffer.count - readOffset) < frameTotalBytes {
                break
            }
            guard let kind = DaemonFrameKind(rawValue: readBuffer[readOffset + 4]) else {
                closeConnection()
                return
            }
            let payloadLength = totalLength - 1
            let payloadStart = readOffset + 5
            let frameEnd = readOffset + frameTotalBytes
            let payload = payloadLength > 0 ? readBuffer.subdata(in: payloadStart..<frameEnd) : Data()
            readOffset = frameEnd

            handleFrame(kind: kind, payload: payload)
            if isClosed { return }
        }

        if readOffset >= readBuffer.count {
            if readBuffer.count > Self.readBufferShrinkThreshold {
                readBuffer = Data()
            } else {
                readBuffer.removeAll(keepingCapacity: true)
            }
            readOffset = 0
        } else if readOffset >= 65536 {
            readBuffer.removeSubrange(0..<readOffset)
            readOffset = 0
        }
    }

    private func handleFrame(kind: DaemonFrameKind, payload: Data) {
        if !isAuthenticated {
            guard kind == .controlRequest else {
                sendResponse(.error(code: "UNAUTHORIZED", message: "Invalid daemon auth token"), closeAfterFlush: true)
                return
            }
            do {
                let envelope = try UnixSocketWire.decodeRequest(payload)
                guard server.verifyAuthToken(envelope.authToken) else {
                    sendResponse(.error(code: "UNAUTHORIZED", message: "Invalid daemon auth token"), closeAfterFlush: true)
                    return
                }
                isAuthenticated = true
                handleControlRequest(envelope.control)
            } catch {
                sendResponse(.error(code: "DECODE_ERROR", message: error.localizedDescription), closeAfterFlush: true)
            }
            return
        }

        if let sessionKey = attachedSessionKey {
            // Long-lived streaming bridge session
            switch kind {
            case .streamInput:
                registry.writeInput(to: sessionKey, data: payload)
            case .streamResize:
                if let (cols, rows, w, h) = UnixSocketWire.decodeResizePayload(payload) {
                    registry.resize(sessionKey: sessionKey, columns: cols, rows: rows, widthPx: w, heightPx: h)
                }
            case .streamRedraw:
                registry.redraw(sessionKey: sessionKey)
            case .controlRequest:
                if let envelope = try? UnixSocketWire.decodeRequest(payload) {
                    handleControlRequest(envelope.control)
                }
            default:
                break
            }
        } else {
            guard kind == .controlRequest else {
                sendResponse(.error(code: "INVALID_FRAME", message: "Expected control request."), closeAfterFlush: true)
                return
            }
            do {
                let envelope = try UnixSocketWire.decodeRequest(payload)
                handleControlRequest(envelope.control)
            } catch {
                sendResponse(.error(code: "DECODE_ERROR", message: error.localizedDescription), closeAfterFlush: true)
            }
        }
    }

    private func handleControlRequest(_ request: DaemonControlRequest) {
        switch request {
        case .ping:
            let pid = ProcessInfo.processInfo.processIdentifier
            let count = registry.sessionCount
            sendResponse(
                .pong(version: DaemonProtocol.version, pid: pid, activeSessionCount: count),
                closeAfterFlush: attachedSessionKey == nil
            )

        case .openOrAttach(
            let sessionKey,
            let title,
            let command,
            let shell,
            let cwd,
            let env,
            let cols,
            let rows,
            let attr,
            let attachStream
        ):
            if attachStream && self.attachedSessionKey != nil {
                sendResponse(
                    .error(code: "ALREADY_ATTACHED", message: "Connection is already attached to a session."),
                    closeAfterFlush: false
                )
                return
            }
            do {
                let (summary, replayData, session) = try registry.openOrAttach(
                    sessionKey: sessionKey,
                    title: title,
                    command: command,
                    shell: shell,
                    workingDirectory: cwd,
                    environment: env,
                    columns: cols,
                    rows: rows,
                    attributes: attr,
                    attachStream: attachStream,
                    clientBridge: attachStream ? self : nil
                )
                if attachStream {
                    self.attachedSessionKey = session.sessionKey
                    cancelIdleTimer()
                    sendResponse(.openedOrAttached(summary: summary, replayData: replayData), closeAfterFlush: false)
                } else {
                    sendResponse(.openedOrAttached(summary: summary, replayData: replayData), closeAfterFlush: true)
                }
            } catch let error as DaemonWireError {
                if case .daemonError(let code, let message) = error {
                    sendResponse(.error(code: code, message: message), closeAfterFlush: attachedSessionKey == nil)
                } else {
                    sendResponse(.error(code: "OPEN_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
                }
            } catch {
                sendResponse(.error(code: "OPEN_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
            }

        case .listSessions:
            let summaries = registry.listSummaries()
            sendResponse(.sessionList(summaries), closeAfterFlush: attachedSessionKey == nil)

        case .captureSession(let target, let full, let lastCommandOnly):
            do {
                let snapshot = try registry.captureSnapshot(target: target)
                let closeAfter = attachedSessionKey == nil
                let targetQueue = queue
                // Offload VT100/ANSI rendering off registry.queue to avoid blocking interactive PTY I/O.
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    let renderer = ScreenRenderer(columns: snapshot.columns, rows: snapshot.rows)
                    renderer.feed(snapshot.replayData)
                    let rendered = renderer.render(includeScrollback: full, lastCommandOnly: lastCommandOnly)
                    let capped = ScreenRenderer.truncateUTF8Lines(
                        rendered,
                        maxByteCount: DaemonProtocol.maxCapturedTextByteCount
                    )
                    targetQueue.async { [weak self] in
                        guard let self, !self.isClosed else { return }
                        self.sendResponse(
                            .captured(summary: snapshot.summary, text: capped),
                            closeAfterFlush: closeAfter && self.attachedSessionKey == nil
                        )
                    }
                }
            } catch let error as DaemonWireError {
                if case .daemonError(let code, let message) = error {
                    sendResponse(.error(code: code, message: message), closeAfterFlush: attachedSessionKey == nil)
                } else {
                    sendResponse(.error(code: "CAPTURE_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
                }
            } catch {
                sendResponse(.error(code: "CAPTURE_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
            }

        case .sendInput(let target, let data):
            do {
                try registry.sendInput(target: target, data: data)
                sendResponse(.ok, closeAfterFlush: attachedSessionKey == nil)
            } catch let error as DaemonWireError {
                if case .daemonError(let code, let message) = error {
                    sendResponse(.error(code: code, message: message), closeAfterFlush: attachedSessionKey == nil)
                } else {
                    sendResponse(.error(code: "SEND_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
                }
            } catch {
                sendResponse(.error(code: "SEND_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
            }

        case .closeSession(let target, let exactMatchOnly):
            do {
                try registry.closeSession(target: target, exactMatchOnly: exactMatchOnly)
                sendResponse(.ok, closeAfterFlush: attachedSessionKey == nil)
            } catch let error as DaemonWireError {
                if case .daemonError(let code, let message) = error {
                    sendResponse(.error(code: code, message: message), closeAfterFlush: attachedSessionKey == nil)
                } else {
                    sendResponse(.error(code: "CLOSE_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
                }
            } catch {
                sendResponse(.error(code: "CLOSE_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
            }

        case .detachSession(let target, let exactMatchOnly):
            do {
                try registry.detachSession(target: target, exactMatchOnly: exactMatchOnly)
                sendResponse(.ok, closeAfterFlush: attachedSessionKey == nil)
            } catch let error as DaemonWireError {
                if case .daemonError(let code, let message) = error {
                    sendResponse(.error(code: code, message: message), closeAfterFlush: attachedSessionKey == nil)
                } else {
                    sendResponse(.error(code: "DETACH_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
                }
            } catch {
                sendResponse(.error(code: "DETACH_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
            }

        case .setAttributes(let target, let attributes, let exactMatchOnly):
            do {
                try registry.setAttributes(target: target, attributes: attributes, exactMatchOnly: exactMatchOnly)
                sendResponse(.ok, closeAfterFlush: attachedSessionKey == nil)
            } catch let error as DaemonWireError {
                if case .daemonError(let code, let message) = error {
                    sendResponse(.error(code: code, message: message), closeAfterFlush: attachedSessionKey == nil)
                } else {
                    sendResponse(.error(code: "SET_ATTR_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
                }
            } catch {
                sendResponse(.error(code: "SET_ATTR_FAILED", message: error.localizedDescription), closeAfterFlush: attachedSessionKey == nil)
            }
        }
    }

    private func sendResponse(_ response: DaemonControlResponse, closeAfterFlush: Bool = false) {
        guard !isClosed else { return }
        guard let data = try? JSONEncoder().encode(response) else {
            closeConnection()
            return
        }
        enqueueFrame(kind: .controlResponse, payload: data, closeAfterFlush: closeAfterFlush)
    }
}
