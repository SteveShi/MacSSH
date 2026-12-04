import Darwin
import Dispatch
import Foundation

#if canImport(MacSSHDaemonShared)
import MacSSHDaemonShared
#endif

/// Thread-safe holder for the original terminal attributes on `STDIN_FILENO` so they can be
/// reliably restored both on normal exit and from a C `atexit` handler under Swift 6 concurrency.
private final class TermiosGuard: @unchecked Sendable {
    static let shared = TermiosGuard()

    private let lock = NSLock()
    private var originalTermios: termios?
    private var rawModeActive = false
    private var originalStdinFlags: Int32?
    private var originalStdoutFlags: Int32?

    func enterRawMode(fd: Int32 = STDIN_FILENO) {
        lock.lock()
        defer { lock.unlock() }

        var orig = termios()
        guard tcgetattr(fd, &orig) == 0 else { return }
        if originalTermios == nil {
            originalTermios = orig
        }
        var raw = orig
        cfmakeraw(&raw)
        if tcsetattr(fd, TCSANOW, &raw) == 0 {
            rawModeActive = true
        }
    }

    func saveDescriptorFlags(stdinFD: Int32 = STDIN_FILENO, stdoutFD: Int32 = STDOUT_FILENO) {
        lock.lock()
        defer { lock.unlock() }

        if originalStdinFlags == nil {
            let flags = fcntl(stdinFD, F_GETFL)
            if flags >= 0 { originalStdinFlags = flags }
        }
        if originalStdoutFlags == nil {
            let flags = fcntl(stdoutFD, F_GETFL)
            if flags >= 0 { originalStdoutFlags = flags }
        }
    }

    func restore(fd: Int32 = STDIN_FILENO, stdoutFD: Int32 = STDOUT_FILENO) {
        lock.lock()
        defer { lock.unlock() }

        if let stdinFlags = originalStdinFlags {
            _ = fcntl(fd, F_SETFL, stdinFlags)
            originalStdinFlags = nil
        }
        if let stdoutFlags = originalStdoutFlags {
            _ = fcntl(stdoutFD, F_SETFL, stdoutFlags)
            originalStdoutFlags = nil
        }
        guard rawModeActive, var orig = originalTermios else { return }
        _ = tcsetattr(fd, TCSANOW, &orig)
        rawModeActive = false
    }
}

private final class BridgeSignalState: @unchecked Sendable {
    private let lock = NSLock()
    private var inPollLoop = false
    private var termPending = false

    func markEnteringPollLoop() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        inPollLoop = true
        return termPending
    }

    func markLeavingPollLoop() {
        lock.lock()
        inPollLoop = false
        lock.unlock()
    }

    /// Returns `true` if the poll loop is active (caller should signal via pipe),
    /// or `false` if we are still in pre-loop handshake (caller should restore termios and exit).
    func handleSIGTERM() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        termPending = true
        return inPollLoop
    }
}

public enum BridgeRunner {
    private static let stdoutHighWater = 256 * 1024
    private static let socketWriteHighWater = 256 * 1024

    public static func run(
        sessionKey: String,
        title: String?,
        cwd: String?,
        shell: String?,
        command: [String]? = nil,
        attributes: [String: String]? = nil
    ) throws -> Never {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)

        let initialSize = queryTerminalSize()

        // Setup non-blocking self-pipe for SIGWINCH + SIGTERM before entering raw mode so
        // SIGTERM at any phase always restores termios & descriptor flags cleanly.
        var signalPipe: [Int32] = [-1, -1]
        if Darwin.pipe(&signalPipe) != 0 {
            throw DaemonWireError.ioError(errno)
        }
        setNonBlockingAndCloexec(signalPipe[0])
        setNonBlockingAndCloexec(signalPipe[1])

        let signalReadFD = signalPipe[0]
        let signalWriteFDBox = ManagedFD(signalPipe[1])
        let signalState = BridgeSignalState()

        atexit {
            TermiosGuard.shared.restore(fd: STDIN_FILENO, stdoutFD: STDOUT_FILENO)
        }
        TermiosGuard.shared.saveDescriptorFlags(stdinFD: STDIN_FILENO, stdoutFD: STDOUT_FILENO)
        TermiosGuard.shared.enterRawMode(fd: STDIN_FILENO)

        signal(SIGWINCH, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let bridgeQueue = DispatchQueue(label: "com.steveshi.macssh.bridge.signals")

        signalWriteFDBox.retainSource()
        let sigwinchSource = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: bridgeQueue)
        sigwinchSource.setEventHandler {
            let wfd = signalWriteFDBox.rawFD
            guard wfd >= 0 else { return }
            var byte: UInt8 = 1
            _ = Darwin.write(wfd, &byte, 1)
        }
        sigwinchSource.setCancelHandler {
            signalWriteFDBox.releaseSource()
        }

        signalWriteFDBox.retainSource()
        let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: bridgeQueue)
        sigtermSource.setEventHandler {
            if signalState.handleSIGTERM() {
                let wfd = signalWriteFDBox.rawFD
                guard wfd >= 0 else { return }
                var byte: UInt8 = 2
                _ = Darwin.write(wfd, &byte, 1)
            } else {
                TermiosGuard.shared.restore(fd: STDIN_FILENO, stdoutFD: STDOUT_FILENO)
                Darwin._exit(143)
            }
        }
        sigtermSource.setCancelHandler {
            signalWriteFDBox.releaseSource()
        }

        sigwinchSource.resume()
        sigtermSource.resume()

        defer {
            signalState.markLeavingPollLoop()
            sigwinchSource.cancel()
            sigtermSource.cancel()
            signalWriteFDBox.requestClose()
            Darwin.close(signalReadFD)
            TermiosGuard.shared.restore(fd: STDIN_FILENO, stdoutFD: STDOUT_FILENO)
        }

        let socketFD = try UnixSocketWire.connectToDaemon(autostart: true)
        defer { Darwin.close(socketFD) }

        // Reload auth token AFTER connectToDaemon succeeds so auto-started daemon's token is used.
        let authToken = DaemonPaths.loadAuthToken()
        let env = ProcessInfo.processInfo.environment

        try UnixSocketWire.writeControlRequest(
            fd: socketFD,
            .openOrAttach(
                sessionKey: sessionKey,
                title: title,
                command: command,
                shell: shell,
                workingDirectory: cwd,
                environment: env,
                columns: initialSize.cols,
                rows: initialSize.rows,
                attributes: attributes,
                attachStream: true
            ),
            authToken: authToken,
            timeoutMs: 5000
        )

        let (respKind, respPayload) = try UnixSocketWire.readFrame(fd: socketFD, timeoutMs: 5000)
        guard respKind == .controlResponse else {
            throw DaemonWireError.invalidFrame
        }

        let response = try UnixSocketWire.decodeControlResponse(respPayload)
        switch response {
        case .openedOrAttached(_, let replayData):
            if !replayData.isEmpty {
                try replayData.withUnsafeBytes { rawBuffer in
                    guard let base = rawBuffer.baseAddress else { return }
                    try UnixSocketWire.writeAllRaw(fd: STDOUT_FILENO, base: base, count: rawBuffer.count, timeoutMs: 5000)
                }
            }
        case .error(let code, let message):
            throw DaemonWireError.daemonError(code: code, message: message)
        default:
            throw DaemonWireError.invalidFrame
        }

        // Send current terminal dimensions and trigger a SIGWINCH redraw for the attached process group.
        let currentSize = queryTerminalSize()
        let initialResizePayload = UnixSocketWire.encodeResizePayload(
            columns: currentSize.cols,
            rows: currentSize.rows,
            widthPx: currentSize.widthPx,
            heightPx: currentSize.heightPx
        )
        try UnixSocketWire.writeFrame(fd: socketFD, kind: .streamResize, payload: initialResizePayload, timeoutMs: 5000)
        try UnixSocketWire.writeFrame(fd: socketFD, kind: .streamRedraw, timeoutMs: 5000)

        // Switch streaming descriptors to non-blocking mode for full-duplex input-priority poll loop.
        setNonBlocking(STDIN_FILENO)
        setNonBlocking(STDOUT_FILENO)
        setNonBlocking(socketFD)

        var inputBuffer = [UInt8](repeating: 0, count: 16 * 1024)
        var socketTempBuffer = [UInt8](repeating: 0, count: 65536)
        var drainScratch = [UInt8](repeating: 0, count: 64)

        var stdoutQueue = NonBlockingByteQueue()
        var socketWriteQueue = NonBlockingByteQueue()
        var socketReadBuffer = Data()
        var socketReadOffset = 0

        var pollFDs = [
            pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
            pollfd(fd: STDOUT_FILENO, events: 0, revents: 0),
            pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0),
            pollfd(fd: signalReadFD, events: Int16(POLLIN), revents: 0)
        ]

        var exitCode: Int32 = 0
        var shouldExit = signalState.markEnteringPollLoop()
        if shouldExit {
            exitCode = 143
        }
        var socketReadEOF = false
        var socketWriteFailed = false

        while !shouldExit {
            pollFDs[0].events = (!socketWriteFailed && socketWriteQueue.byteCount < socketWriteHighWater) ? Int16(POLLIN) : 0
            pollFDs[0].revents = 0

            pollFDs[1].events = stdoutQueue.isEmpty ? 0 : Int16(POLLOUT)
            pollFDs[1].revents = 0

            var sockEvents: Int16 = 0
            if !socketReadEOF && stdoutQueue.byteCount < stdoutHighWater {
                sockEvents |= Int16(POLLIN)
            }
            if !socketWriteFailed && !socketWriteQueue.isEmpty {
                sockEvents |= Int16(POLLOUT)
            }
            // Set fd = -1 when not interested in socket events so POLLHUP cannot busy-spin while draining STDOUT.
            pollFDs[2].fd = sockEvents == 0 ? -1 : socketFD
            pollFDs[2].events = sockEvents
            pollFDs[2].revents = 0

            pollFDs[3].events = Int16(POLLIN)
            pollFDs[3].revents = 0

            let ready = Darwin.poll(&pollFDs, 4, -1)
            if ready < 0 {
                if errno == EINTR || errno == EAGAIN {
                    continue
                }
                break
            }

            // Priority 1: Incoming bytes from STDIN (Ctrl+C / interactive typing must NEVER starve behind flood output).
            if (pollFDs[0].revents & Int16(POLLIN)) != 0 {
                while !socketWriteFailed && socketWriteQueue.byteCount < socketWriteHighWater {
                    let bytesRead = Darwin.read(STDIN_FILENO, &inputBuffer, inputBuffer.count)
                    if bytesRead > 0 {
                        let chunk = Data(bytes: inputBuffer, count: bytesRead)
                        if let frame = try? UnixSocketWire.encodeFrame(kind: .streamInput, payload: chunk) {
                            socketWriteQueue.enqueue(frame)
                            if case .error = socketWriteQueue.flush(to: socketFD) {
                                socketWriteFailed = true
                                socketWriteQueue.removeAll()
                                break
                            }
                        }
                        continue
                    }
                    if bytesRead == 0 {
                        // STDIN reached EOF (GhosttySurfaceView closed): detach cleanly without killing daemon session.
                        shouldExit = true
                        break
                    }
                    if errno == EINTR {
                        continue
                    }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        break
                    }
                    // EIO on PTY slave means the master side closed: detach cleanly.
                    shouldExit = true
                    break
                }
                if shouldExit { break }
            } else if (pollFDs[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                break
            }

            // Priority 2: SIGWINCH & SIGTERM events via self-pipe.
            if (pollFDs[3].revents & Int16(POLLIN)) != 0 {
                var sawResize = false
                var sawTerminate = false
                while true {
                    let n = Darwin.read(signalReadFD, &drainScratch, drainScratch.count)
                    if n > 0 {
                        for i in 0..<n {
                            if drainScratch[i] == 2 {
                                sawTerminate = true
                            } else if drainScratch[i] == 1 {
                                sawResize = true
                            }
                        }
                        continue
                    }
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                if sawTerminate {
                    exitCode = 143
                    drainStdoutBeforeExit(&stdoutQueue, fd: STDOUT_FILENO)
                    shouldExit = true
                    break
                }
                if sawResize && !socketWriteFailed {
                    let size = queryTerminalSize()
                    let payload = UnixSocketWire.encodeResizePayload(
                        columns: size.cols,
                        rows: size.rows,
                        widthPx: size.widthPx,
                        heightPx: size.heightPx
                    )
                    if let frame = try? UnixSocketWire.encodeFrame(kind: .streamResize, payload: payload) {
                        socketWriteQueue.enqueue(frame)
                        if case .error = socketWriteQueue.flush(to: socketFD) {
                            socketWriteFailed = true
                            socketWriteQueue.removeAll()
                        }
                    }
                }
            }

            // Priority 3: Flush queued client->daemon frames when socket is writable.
            if (pollFDs[2].revents & Int16(POLLOUT)) != 0 && !socketWriteFailed && !socketWriteQueue.isEmpty {
                if case .error = socketWriteQueue.flush(to: socketFD) {
                    socketWriteFailed = true
                    socketWriteQueue.removeAll()
                }
            }

            // Priority 4: Drain queued daemon->terminal output to STDOUT in bounded slices.
            if (pollFDs[1].revents & Int16(POLLOUT)) != 0 && !stdoutQueue.isEmpty {
                if case .error = stdoutQueue.flush(to: STDOUT_FILENO, maxBytes: 128 * 1024) {
                    break
                }
            } else if (pollFDs[1].revents & Int16(POLLERR | POLLNVAL)) != 0 {
                break
            }

            // Priority 5: Read daemon->client frames from socket when stdout queue is below high-water mark.
            // Never break early on POLLHUP: keep draining socketFD until read() returns 0 so trailing
            // output and `.streamSessionExit` (exit code) are never lost under backpressure.
            if !socketReadEOF && stdoutQueue.byteCount < stdoutHighWater &&
                (pollFDs[2].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                var readThisTurn = 0
                let maxSocketReadPerTurn = 64 * 1024

                while readThisTurn < maxSocketReadPerTurn {
                    let limit = min(socketTempBuffer.count, maxSocketReadPerTurn - readThisTurn)
                    let n = Darwin.read(socketFD, &socketTempBuffer, limit)
                    if n > 0 {
                        readThisTurn += n
                        socketReadBuffer.append(socketTempBuffer, count: n)
                        continue
                    }
                    if n == 0 {
                        socketReadEOF = true
                        break
                    }
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    socketReadEOF = true
                    break
                }

                // Parse all complete frames received so far.
                while (socketReadBuffer.count - socketReadOffset) >= 5 {
                    let length: UInt32 = socketReadBuffer.withUnsafeBytes { raw in
                        raw.loadUnaligned(fromByteOffset: socketReadOffset, as: UInt32.self).bigEndian
                    }
                    let totalLength = Int(length)
                    guard totalLength >= 1, totalLength <= DaemonProtocol.maxFrameByteCount else {
                        shouldExit = true
                        break
                    }
                    let frameTotalBytes = 4 + totalLength
                    if (socketReadBuffer.count - socketReadOffset) < frameTotalBytes {
                        break
                    }
                    guard let kind = DaemonFrameKind(rawValue: socketReadBuffer[socketReadOffset + 4]) else {
                        shouldExit = true
                        break
                    }
                    let payloadLength = totalLength - 1
                    let payloadStart = socketReadOffset + 5
                    let frameEnd = socketReadOffset + frameTotalBytes
                    let payload = payloadLength > 0 ? socketReadBuffer.subdata(in: payloadStart..<frameEnd) : Data()
                    socketReadOffset = frameEnd

                    switch kind {
                    case .streamOutput:
                        if !payload.isEmpty {
                            stdoutQueue.enqueue(payload)
                            if case .error = stdoutQueue.flush(to: STDOUT_FILENO, maxBytes: 64 * 1024) {
                                shouldExit = true
                            }
                        }
                    case .streamSessionExit:
                        exitCode = UnixSocketWire.decodeExitPayload(payload)
                        drainStdoutBeforeExit(&stdoutQueue, fd: STDOUT_FILENO)
                        shouldExit = true
                    case .controlResponse:
                        if case .error(_, let message) = try? UnixSocketWire.decodeControlResponse(payload) {
                            let errBytes = Array("macssh-cli bridge error: \(message)\r\n".utf8)
                            try? UnixSocketWire.writeAll(fd: STDERR_FILENO, bytes: errBytes)
                        }
                    default:
                        break
                    }

                    if shouldExit { break }
                }

                if socketReadOffset >= socketReadBuffer.count {
                    socketReadBuffer.removeAll(keepingCapacity: true)
                    socketReadOffset = 0
                } else if socketReadOffset >= 65536 {
                    socketReadBuffer.removeSubrange(0..<socketReadOffset)
                    socketReadOffset = 0
                }

                if socketReadEOF && !shouldExit {
                    drainStdoutBeforeExit(&stdoutQueue, fd: STDOUT_FILENO)
                    shouldExit = true
                }
            } else if (pollFDs[2].revents & Int16(POLLNVAL)) != 0 {
                drainStdoutBeforeExit(&stdoutQueue, fd: STDOUT_FILENO)
                shouldExit = true
            }
        }

        signalState.markLeavingPollLoop()
        sigwinchSource.cancel()
        sigtermSource.cancel()
        signalWriteFDBox.requestClose()
        Darwin.close(signalReadFD)
        TermiosGuard.shared.restore(fd: STDIN_FILENO, stdoutFD: STDOUT_FILENO)
        Darwin.close(socketFD)
        Darwin.exit(exitCode)
    }

    private static func drainStdoutBeforeExit(_ queue: inout NonBlockingByteQueue, fd: Int32) {
        let deadlineNs = DispatchTime.now().uptimeNanoseconds &+ 500_000_000
        while !queue.isEmpty {
            switch queue.flush(to: fd) {
            case .drained, .error:
                return
            case .wouldBlock, .budgetReached:
                let nowNs = DispatchTime.now().uptimeNanoseconds
                if nowNs >= deadlineNs {
                    return
                }
                let remainingMs = max(1, min(50, Int32((deadlineNs - nowNs) / 1_000_000)))
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let rc = Darwin.poll(&pfd, 1, remainingMs)
                if rc < 0 && errno != EINTR {
                    return
                }
                if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                    return
                }
            }
        }
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func setNonBlockingAndCloexec(_ fd: Int32) {
        let fdFlags = fcntl(fd, F_GETFD)
        if fdFlags >= 0 {
            _ = fcntl(fd, F_SETFD, fdFlags | FD_CLOEXEC)
        }
        setNonBlocking(fd)
    }

    private static func queryTerminalSize() -> (cols: UInt16, rows: UInt16, widthPx: UInt16, heightPx: UInt16) {
        var ws = winsize()
        if ioctl(STDIN_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 {
            return (ws.ws_col, ws.ws_row, ws.ws_xpixel, ws.ws_ypixel)
        }
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 {
            return (ws.ws_col, ws.ws_row, ws.ws_xpixel, ws.ws_ypixel)
        }
        return (DaemonProtocol.defaultColumns, DaemonProtocol.defaultRows, 0, 0)
    }
}
