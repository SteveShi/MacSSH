import Darwin
import Foundation

enum PTYSessionError: Error, LocalizedError, Sendable {
    case pipeCreationFailed(Int32)
    case forkptyFailed(Int32)
    case execFailed(step: Int32, errno: Int32, path: String)

    var errorDescription: String? {
        switch self {
        case .pipeCreationFailed(let code):
            return "Failed to create exec status pipe: \(String(cString: strerror(code)))"
        case .forkptyFailed(let code):
            return "forkpty() failed: \(String(cString: strerror(code)))"
        case .execFailed(let step, let code, let path):
            let stage = step == 1 ? "chdir" : "execve(\(path))"
            return "Child failed during \(stage): \(String(cString: strerror(code)))"
        }
    }
}

/// Fixed-capacity circular byte buffer used for PTY replay history without O(N) reallocations per read.
private struct ReplayRingBuffer {
    let capacity: Int
    private var storage: [UInt8] = []
    private var writeIndex: Int = 0
    private var count: Int = 0

    init(capacity: Int) {
        self.capacity = max(0, capacity)
    }

    mutating func append(_ bytes: UnsafeRawBufferPointer) {
        guard capacity > 0, let srcBase = bytes.baseAddress, !bytes.isEmpty else { return }
        let n = bytes.count

        if storage.isEmpty {
            storage = [UInt8](repeating: 0, count: capacity)
        }

        if n >= capacity {
            let tailStart = n - capacity
            storage.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase, srcBase.advanced(by: tailStart), capacity)
            }
            writeIndex = 0
            count = capacity
            return
        }

        let firstPart = min(n, capacity - writeIndex)
        let secondPart = n - firstPart
        storage.withUnsafeMutableBytes { dst in
            guard let dstBase = dst.baseAddress else { return }
            memcpy(dstBase.advanced(by: writeIndex), srcBase, firstPart)
            if secondPart > 0 {
                memcpy(dstBase, srcBase.advanced(by: firstPart), secondPart)
            }
        }
        writeIndex = (writeIndex + n) % capacity
        count = min(capacity, count + n)
    }

    func snapshot() -> Data {
        guard count > 0 else { return Data() }
        if count < capacity || writeIndex == 0 {
            return Data(storage[0..<count])
        }
        var result = Data(capacity: count)
        result.append(contentsOf: storage[writeIndex..<capacity])
        result.append(contentsOf: storage[0..<writeIndex])
        return result
    }
}

/// Manages a single local pseudo-terminal (`forkpty`) and its child process (`execve`).
/// All mutable state and DispatchSources are serialized on the registry queue passed at initialization.
final class PTYSession: @unchecked Sendable {
    let shortID: UInt64
    let sessionKey: String
    var title: String
    let shellBasename: String
    let childPID: pid_t
    private let masterFDBox: ManagedFD
    var masterFD: Int32 { masterFDBox.rawFD }
    private(set) var columns: UInt16
    private(set) var rows: UInt16
    private(set) var foregroundProcessName: String
    private(set) var isForegroundShell: Bool
    private(set) var currentDirectory: String?
    let createdAt: Date
    var attributes: [String: String]
    private var replayRing = ReplayRingBuffer(capacity: DaemonProtocol.maxReplayByteCount)
    var replayBuffer: Data { replayRing.snapshot() }

    func seedReplayBuffer(_ data: Data) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            replayRing.append(raw)
        }
    }
    private(set) var isClosed = false
    private var isReadSuspended = false
    private var isWriteSuspended = false

    var onOutput: ((String, Data) -> Void)?
    var onExit: ((String, Int32) -> Void)?
    var onInputDrained: ((String) -> Void)?

    private static let inputHighWaterMark = 512 * 1024
    private static let inputLowWaterMark = 128 * 1024

    var isInputBackpressured: Bool {
        pendingInput.byteCount >= Self.inputHighWaterMark
    }

    private let queue: DispatchQueue
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var processSource: DispatchSourceProcess?
    private var killGraceTimer: DispatchSourceTimer?
    private var exitPollTimer: DispatchSourceTimer?

    private var pendingInput = NonBlockingByteQueue()
    private var readTempBuffer = [UInt8](repeating: 0, count: 65536)
    private var lastMetadataRefreshNs: UInt64 = 0
    private var hasReapedChild = false
    private var exitNotified = false
    private var reapedExitCode: Int32 = 0
    private var exitPollAttempts = 0

    private static let allowedDaemonEnvKeys: Set<String> = [
        "HOME", "USER", "LOGNAME", "PATH", "LANG", "LC_ALL", "LC_CTYPE",
        "TMPDIR", "TERM", "TERM_PROGRAM", "COLORTERM", "SSH_AUTH_SOCK"
    ]

    private static let knownShellNames: Set<String> = [
        "zsh", "bash", "sh", "fish", "dash", "ksh", "tcsh", "csh", "nu", "elvish", "xonsh"
    ]

    init(
        shortID: UInt64,
        sessionKey: String,
        title: String,
        command: [String]?,
        shell: String?,
        workingDirectory: String?,
        environment: [String: String]?,
        columns: UInt16,
        rows: UInt16,
        attributes: [String: String]?,
        queue: DispatchQueue
    ) throws {
        self.shortID = shortID
        self.sessionKey = sessionKey
        self.title = title
        self.queue = queue
        self.createdAt = Date()
        self.attributes = attributes ?? [:]

        let clampedCols = max(1, min(columns == 0 ? DaemonProtocol.defaultColumns : columns, DaemonProtocol.maximumColumns))
        let clampedRows = max(1, min(rows == 0 ? DaemonProtocol.defaultRows : rows, DaemonProtocol.maximumRows))
        self.columns = clampedCols
        self.rows = clampedRows

        let resolvedShell = Self.resolveLoginShell(preferred: shell, environment: environment)
        self.shellBasename = URL(fileURLWithPath: resolvedShell).lastPathComponent.lowercased()

        let resolvedWorkDir = Self.resolveWorkingDirectory(workingDirectory)
        self.currentDirectory = resolvedWorkDir

        let mergedEnv = Self.buildEnvironment(
            custom: environment,
            shellPath: resolvedShell,
            shortID: shortID,
            sessionKey: sessionKey
        )

        let (executablePath, argvStrings) = Self.resolveCommand(
            command: command,
            shellPath: resolvedShell,
            pathEnv: mergedEnv["PATH"]
        )

        let initialProcName = URL(fileURLWithPath: executablePath).lastPathComponent
        self.foregroundProcessName = initialProcName
        self.isForegroundShell = Self.isShellProcess(name: initialProcName, shellBasename: self.shellBasename)

        // Pre-allocate all C strings BEFORE forkpty so the child only runs async-signal-safe syscalls.
        let cExecPath = strdup(executablePath)
        let cWorkDir = strdup(resolvedWorkDir)
        var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgv.append(nil)

        let envStrings = mergedEnv.map { "\($0.key)=\($0.value)" }
        var cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        cEnvp.append(nil)

        defer {
            if let cExecPath { free(cExecPath) }
            if let cWorkDir { free(cWorkDir) }
            for ptr in cArgv where ptr != nil { free(ptr) }
            for ptr in cEnvp where ptr != nil { free(ptr) }
        }

        var errPipe: [Int32] = [-1, -1]
        guard Darwin.pipe(&errPipe) == 0 else {
            throw PTYSessionError.pipeCreationFailed(errno)
        }
        _ = fcntl(errPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(errPipe[1], F_SETFD, FD_CLOEXEC)
        let errReadFlags = fcntl(errPipe[0], F_GETFL)
        if errReadFlags >= 0 {
            _ = fcntl(errPipe[0], F_SETFL, errReadFlags | O_NONBLOCK)
        }

        // Precompute FD upper bound before forkpty so the child only performs async-signal-safe calls.
        let maxCloseFD = min(max(Int32(getdtablesize()), 3), 1024)

        var ws = winsize(
            ws_row: clampedRows,
            ws_col: clampedCols,
            ws_xpixel: 0,
            ws_ypixel: 0
        )

        var master: Int32 = -1
        let spawnedPID: pid_t = cArgv.withUnsafeMutableBufferPointer { argvBuf in
            cEnvp.withUnsafeMutableBufferPointer { envpBuf in
                let pid = forkpty(&master, nil, nil, &ws)
                if pid == 0 {
                    // Child process: strictly async-signal-safe calls only.
                    Darwin.close(errPipe[0])
                    var fd: Int32 = 3
                    while fd < maxCloseFD {
                        if fd != errPipe[1] {
                            Darwin.close(fd)
                        }
                        fd += 1
                    }

                    var emptyMask = sigset_t()
                    sigemptyset(&emptyMask)
                    _ = sigprocmask(SIG_SETMASK, &emptyMask, nil)
                    _ = Darwin.signal(SIGPIPE, SIG_DFL)
                    _ = Darwin.signal(SIGINT, SIG_DFL)
                    _ = Darwin.signal(SIGQUIT, SIG_DFL)
                    _ = Darwin.signal(SIGTERM, SIG_DFL)
                    _ = Darwin.signal(SIGHUP, SIG_DFL)
                    _ = Darwin.signal(SIGCHLD, SIG_DFL)
                    _ = Darwin.signal(SIGTSTP, SIG_DFL)
                    _ = Darwin.signal(SIGTTIN, SIG_DFL)
                    _ = Darwin.signal(SIGTTOU, SIG_DFL)

                    if let cWorkDir {
                        if Darwin.chdir(cWorkDir) != 0 {
                            var failure: (Int32, Int32) = (1, errno)
                            _ = withUnsafeBytes(of: &failure) { raw in
                                Darwin.write(errPipe[1], raw.baseAddress, raw.count)
                            }
                            Darwin.close(errPipe[1])
                            Darwin._exit(126)
                        }
                    }

                    if let cExecPath,
                       let argvBase = argvBuf.baseAddress,
                       let envpBase = envpBuf.baseAddress {
                        _ = Darwin.execve(cExecPath, argvBase, envpBase)
                    }

                    var failure: (Int32, Int32) = (2, errno)
                    _ = withUnsafeBytes(of: &failure) { raw in
                        Darwin.write(errPipe[1], raw.baseAddress, raw.count)
                    }
                    Darwin.close(errPipe[1])
                    Darwin._exit(127)
                }
                return pid
            }
        }

        if spawnedPID < 0 {
            Darwin.close(errPipe[0])
            Darwin.close(errPipe[1])
            if master >= 0 { Darwin.close(master) }
            throw PTYSessionError.forkptyFailed(errno)
        }

        let fdFlags = fcntl(master, F_GETFD)
        if fdFlags >= 0 {
            _ = fcntl(master, F_SETFD, fdFlags | FD_CLOEXEC)
        }
        let flFlags = fcntl(master, F_GETFL)
        if flFlags >= 0 {
            _ = fcntl(master, F_SETFL, flFlags | O_NONBLOCK)
        }

        Darwin.close(errPipe[1])
        var childFailure: (Int32, Int32) = (0, 0)
        let failureBytesRead: Int = withUnsafeMutableBytes(of: &childFailure) { raw in
            guard let base = raw.baseAddress else { return 0 }
            let deadlineNs = DispatchTime.now().uptimeNanoseconds &+ 5_000_000_000
            var offset = 0
            while offset < raw.count {
                let n = Darwin.read(errPipe[0], base.advanced(by: offset), raw.count - offset)
                if n > 0 {
                    offset += n
                    continue
                }
                if n == 0 {
                    break
                }
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    let now = DispatchTime.now().uptimeNanoseconds
                    if now >= deadlineNs {
                        break
                    }
                    let remainingMs = max(1, min(100, Int32((deadlineNs - now) / 1_000_000)))
                    var pfd = pollfd(fd: errPipe[0], events: Int16(POLLIN), revents: 0)
                    _ = Darwin.poll(&pfd, 1, remainingMs)
                    continue
                }
                break
            }
            return offset
        }
        Darwin.close(errPipe[0])

        if failureBytesRead > 0 && childFailure.0 != 0 {
            if master >= 0 { Darwin.close(master) }
            var status: Int32 = 0
            var rc: pid_t
            repeat {
                rc = waitpid(spawnedPID, &status, 0)
            } while rc < 0 && errno == EINTR
            throw PTYSessionError.execFailed(step: childFailure.0, errno: childFailure.1, path: executablePath)
        }

        self.childPID = spawnedPID
        self.masterFDBox = ManagedFD(master)
    }

    func start() {
        let fd = masterFDBox.rawFD
        guard !isClosed, fd >= 0 else { return }

        let fdBox = masterFDBox
        fdBox.retainSource()
        let rSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        rSource.setEventHandler { [weak self] in
            self?.handleReadable()
        }
        rSource.setCancelHandler {
            fdBox.releaseSource()
        }
        self.readSource = rSource
        rSource.resume()

        let pSource = DispatchSource.makeProcessSource(identifier: childPID, eventMask: .exit, queue: queue)
        pSource.setEventHandler { [weak self] in
            self?.handleProcessExitEvent()
        }
        self.processSource = pSource
        pSource.resume()

        refreshProcessMetadata(force: true)
    }

    /// Writes input bytes to the PTY master without blocking or truncating when exceeding XNU TTYHOG.
    @discardableResult
    func write(_ data: Data) -> Bool {
        let fd = masterFDBox.rawFD
        guard !isClosed, fd >= 0 else { return false }
        guard !data.isEmpty else { return true }
        guard pendingInput.byteCount + data.count <= DaemonProtocol.maxPendingInputByteCount else {
            return false
        }

        let wasEmpty = pendingInput.isEmpty
        pendingInput.enqueue(data)

        if wasEmpty {
            switch pendingInput.flush(to: fd) {
            case .drained:
                return true
            case .wouldBlock, .budgetReached:
                armWriteSourceIfNeeded()
                return true
            case .error:
                pendingInput.removeAll()
                disarmWriteSource()
                return false
            }
        } else {
            armWriteSourceIfNeeded()
            return true
        }
    }

    func resize(columns: UInt16, rows: UInt16, widthPx: UInt16 = 0, heightPx: UInt16 = 0) {
        guard !isClosed, masterFD >= 0 else { return }
        let clampedCols = max(1, min(columns, DaemonProtocol.maximumColumns))
        let clampedRows = max(1, min(rows, DaemonProtocol.maximumRows))
        self.columns = clampedCols
        self.rows = clampedRows
        var ws = winsize(
            ws_row: clampedRows,
            ws_col: clampedCols,
            ws_xpixel: widthPx,
            ws_ypixel: heightPx
        )
        _ = ioctl(masterFD, UInt(TIOCSWINSZ), &ws)
    }

    func redrawForeground() {
        guard !isClosed, masterFD >= 0 else { return }
        let pgrp = tcgetpgrp(masterFD)
        if pgrp > 0 {
            _ = Darwin.kill(-pgrp, SIGWINCH)
        } else if childPID > 0 {
            _ = Darwin.kill(-childPID, SIGWINCH)
            _ = Darwin.kill(childPID, SIGWINCH)
        }
    }

    func terminate() {
        guard !isClosed else { return }

        let foregroundPgrp: pid_t = masterFD >= 0 ? tcgetpgrp(masterFD) : -1
        if !hasReapedChild && childPID > 0 {
            if foregroundPgrp > 0 {
                _ = Darwin.kill(-foregroundPgrp, SIGHUP)
            }
            _ = Darwin.kill(-childPID, SIGHUP)
            _ = Darwin.kill(childPID, SIGHUP)
        }

        if pollChildExitNonBlocking() {
            closeResourcesAndNotifyExit()
            return
        }

        guard killGraceTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(1500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.killGraceTimer?.cancel()
            self.killGraceTimer = nil
            if !self.hasReapedChild && self.childPID > 0 {
                if foregroundPgrp > 0 {
                    _ = Darwin.kill(-foregroundPgrp, SIGKILL)
                }
                _ = Darwin.kill(-self.childPID, SIGKILL)
                _ = Darwin.kill(self.childPID, SIGKILL)
                _ = self.pollChildExitNonBlocking()
            }
            self.closeResourcesAndNotifyExit()
        }
        self.killGraceTimer = timer
        timer.resume()
    }

    func refreshProcessMetadata(force: Bool = false) {
        guard !isClosed, childPID > 0 else { return }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        if !force && (nowNs - lastMetadataRefreshNs) < 250_000_000 {
            return
        }
        lastMetadataRefreshNs = nowNs

        let pgrp = masterFD >= 0 ? tcgetpgrp(masterFD) : -1
        let targetPID = pgrp > 0 ? pgrp : childPID

        if let procName = Self.queryProcessName(pid: targetPID) ?? Self.queryProcessName(pid: childPID) {
            let clean = procName.hasPrefix("-") ? String(procName.dropFirst()) : procName
            if !clean.isEmpty {
                self.foregroundProcessName = clean
                self.isForegroundShell = Self.isShellProcess(name: clean, shellBasename: shellBasename)
            }
        }

        if let cwd = Self.queryCurrentDirectory(pid: targetPID) ?? Self.queryCurrentDirectory(pid: childPID) {
            self.currentDirectory = cwd
        }
    }

    func suspendReading() {
        guard !isClosed, !isReadSuspended, let readSource else { return }
        isReadSuspended = true
        readSource.suspend()
    }

    func resumeReading() {
        guard !isClosed, isReadSuspended, let readSource else { return }
        isReadSuspended = false
        readSource.resume()
    }

    // MARK: - Private I/O & Process Handlers

    private func handleReadable() {
        guard !isClosed, masterFD >= 0 else { return }
        let drainedEOF = drainRemainingOutput(maxBytes: 64 * 1024)

        if drainedEOF {
            suspendReading()
            if pollChildExitNonBlocking() {
                finishExitIfNeeded()
            } else {
                scheduleExitPollTimer()
            }
        }
    }

    /// Drains up to `maxBytes` currently readable from `masterFD` per turn so control/input sources on the shared queue are never starved.
    /// Returns `true` if EOF or terminal hangup occurred.
    @discardableResult
    private func drainRemainingOutput(maxBytes: Int) -> Bool {
        let fd = masterFDBox.rawFD
        guard fd >= 0 else { return true }
        var reachedEOF = false
        var totalRead = 0

        while totalRead < maxBytes {
            let chunkLimit = min(readTempBuffer.count, maxBytes - totalRead)
            let n = Darwin.read(fd, &readTempBuffer, chunkLimit)
            if n > 0 {
                totalRead += n
                let chunk = Data(bytes: readTempBuffer, count: n)
                readTempBuffer.withUnsafeBytes { rawBuffer in
                    replayRing.append(UnsafeRawBufferPointer(rebasing: rawBuffer.prefix(n)))
                }
                onOutput?(sessionKey, chunk)
                if isReadSuspended {
                    break
                }
                continue
            }
            if n == 0 {
                reachedEOF = true
                break
            }
            if errno == EINTR {
                continue
            }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            }
            // EIO or EBADF on a PTY master indicates the slave side closed.
            reachedEOF = true
            break
        }
        return reachedEOF
    }

    private func armWriteSourceIfNeeded() {
        let fd = masterFDBox.rawFD
        guard !isClosed, fd >= 0 else { return }
        if let wSource = writeSource {
            if isWriteSuspended {
                isWriteSuspended = false
                wSource.resume()
            }
            return
        }
        let fdBox = masterFDBox
        fdBox.retainSource()
        let wSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        wSource.setEventHandler { [weak self] in
            self?.handleWritable()
        }
        wSource.setCancelHandler {
            fdBox.releaseSource()
        }
        self.writeSource = wSource
        self.isWriteSuspended = false
        wSource.resume()
    }

    private func disarmWriteSource() {
        guard let wSource = writeSource, !isWriteSuspended else { return }
        isWriteSuspended = true
        wSource.suspend()
    }

    private func handleWritable() {
        let fd = masterFDBox.rawFD
        guard !isClosed, fd >= 0 else {
            pendingInput.removeAll()
            disarmWriteSource()
            return
        }
        guard !pendingInput.isEmpty else {
            disarmWriteSource()
            return
        }

        switch pendingInput.flush(to: fd) {
        case .drained:
            disarmWriteSource()
            onInputDrained?(sessionKey)
        case .wouldBlock, .budgetReached:
            if pendingInput.byteCount <= Self.inputLowWaterMark {
                onInputDrained?(sessionKey)
            }
        case .error:
            pendingInput.removeAll()
            disarmWriteSource()
            onInputDrained?(sessionKey)
        }
    }

    private func handleProcessExitEvent() {
        guard !isClosed else { return }
        _ = drainRemainingOutput(maxBytes: DaemonProtocol.maxReplayByteCount)
        if pollChildExitNonBlocking() {
            finishExitIfNeeded()
        } else {
            scheduleExitPollTimer()
        }
    }

    private func scheduleExitPollTimer() {
        guard exitPollTimer == nil, !isClosed else { return }
        exitPollAttempts = 0
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(40), repeating: .milliseconds(40))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.exitPollAttempts += 1
            _ = self.drainRemainingOutput(maxBytes: DaemonProtocol.maxReplayByteCount)
            if self.pollChildExitNonBlocking() || self.exitPollAttempts >= 25 {
                self.exitPollTimer?.cancel()
                self.exitPollTimer = nil
                self.finishExitIfNeeded()
            }
        }
        self.exitPollTimer = timer
        timer.resume()
    }

    @discardableResult
    private func pollChildExitNonBlocking() -> Bool {
        if hasReapedChild { return true }
        guard childPID > 0 else { return true }
        var status: Int32 = 0
        var rc: pid_t
        repeat {
            rc = waitpid(childPID, &status, WNOHANG)
        } while rc < 0 && errno == EINTR
        if rc == childPID {
            hasReapedChild = true
            reapedExitCode = Self.decodeWaitStatus(status)
            return true
        }
        if rc < 0 && errno == ECHILD {
            hasReapedChild = true
            reapedExitCode = 0
            return true
        }
        return false
    }

    private func finishExitIfNeeded() {
        closeResourcesAndNotifyExit()
    }

    private func closeResourcesAndNotifyExit() {
        guard !isClosed else { return }
        isClosed = true

        if let rSource = readSource {
            if isReadSuspended {
                rSource.resume()
                isReadSuspended = false
            }
            rSource.cancel()
            readSource = nil
        }

        if let wSource = writeSource {
            if isWriteSuspended {
                wSource.resume()
                isWriteSuspended = false
            }
            wSource.cancel()
            writeSource = nil
        }
        pendingInput.removeAll()

        processSource?.cancel()
        processSource = nil

        killGraceTimer?.cancel()
        killGraceTimer = nil

        exitPollTimer?.cancel()
        exitPollTimer = nil

        // Close masterFD strictly after all DispatchSources have fired their cancel handlers.
        masterFDBox.requestClose()

        _ = pollChildExitNonBlocking()
        if !hasReapedChild && childPID > 0 {
            hasReapedChild = true
            ProcessReaper.shared.reap(pid: childPID)
        }

        if !exitNotified {
            exitNotified = true
            onExit?(sessionKey, reapedExitCode)
        }
    }

    // MARK: - Static Helpers

    private static func decodeWaitStatus(_ status: Int32) -> Int32 {
        let wstatus = status & 0x7F
        if wstatus == 0 {
            return (status >> 8) & 0xFF
        }
        if wstatus != 0x7F && wstatus != 0 {
            return 128 + wstatus
        }
        return 0
    }

    private static func queryProcessName(pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var bsdInfo = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let rc = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, size)
        guard rc == size else { return nil }

        let fullName = withUnsafePointer(to: &bsdInfo.pbi_name) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) * 2) {
                String(cString: $0)
            }
        }
        if !fullName.isEmpty {
            return fullName
        }
        let commName = withUnsafePointer(to: &bsdInfo.pbi_comm) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) {
                String(cString: $0)
            }
        }
        return commName.isEmpty ? nil : commName
    }

    private static func queryCurrentDirectory(pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var vnodeInfo = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        let rc = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnodeInfo, size)
        guard rc == size else { return nil }

        let path = withUnsafePointer(to: &vnodeInfo.pvi_cdir.vip_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) {
                String(cString: $0)
            }
        }
        return path.isEmpty ? nil : path
    }

    private static func isShellProcess(name: String, shellBasename: String) -> Bool {
        let cleaned = (name.hasPrefix("-") ? String(name.dropFirst()) : name)
        let base = URL(fileURLWithPath: cleaned).lastPathComponent.lowercased()
        return base == shellBasename || knownShellNames.contains(base)
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        return fm.isExecutableFile(atPath: path)
    }

    private static func resolveLoginShell(preferred: String?, environment: [String: String]?) -> String {
        if let preferred, !preferred.isEmpty, isExecutableRegularFile(atPath: preferred) {
            return preferred
        }
        if let envShell = environment?["SHELL"], !envShell.isEmpty, isExecutableRegularFile(atPath: envShell) {
            return envShell
        }
        if let procShell = ProcessInfo.processInfo.environment["SHELL"], !procShell.isEmpty, isExecutableRegularFile(atPath: procShell) {
            return procShell
        }
        if let pw = getpwuid(getuid()), let shellPtr = pw.pointee.pw_shell {
            let pwShell = String(cString: shellPtr)
            if !pwShell.isEmpty, isExecutableRegularFile(atPath: pwShell) {
                return pwShell
            }
        }
        if isExecutableRegularFile(atPath: "/bin/zsh") {
            return "/bin/zsh"
        }
        return "/bin/sh"
    }

    private static func resolveWorkingDirectory(_ requested: String?) -> String {
        let fm = FileManager.default
        if let requested, !requested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (requested as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue {
                return expanded
            }
        }
        let home = NSHomeDirectory()
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: home, isDirectory: &isDir), isDir.boolValue {
            return home
        }
        return "/"
    }

    private static func buildEnvironment(
        custom: [String: String]?,
        shellPath: String,
        shortID: UInt64,
        sessionKey: String
    ) -> [String: String] {
        // Start from a minimal safe allowlist from daemon env so daemon startup secrets
        // are never leaked into child shells.
        var env: [String: String] = [:]
        for (key, value) in ProcessInfo.processInfo.environment where allowedDaemonEnvKeys.contains(key) {
            env[key] = value
        }

        if let custom {
            for (k, v) in custom {
                if k.uppercased().hasPrefix("DYLD_") {
                    continue
                }
                if k == "TERM" && (v.isEmpty || v == "dumb") {
                    continue
                }
                env[k] = v
            }
        }

        if env["TERM"] == nil || env["TERM"] == "dumb" || env["TERM"]?.isEmpty == true {
            env["TERM"] = "xterm-256color"
        }
        if env["COLORTERM"] == nil || env["COLORTERM"]?.isEmpty == true {
            env["COLORTERM"] = "truecolor"
        }
        if env["TERM_PROGRAM"] == nil || env["TERM_PROGRAM"]?.isEmpty == true {
            env["TERM_PROGRAM"] = "ghostty"
        }
        if env["TERM_PROGRAM_VERSION"] == nil || env["TERM_PROGRAM_VERSION"]?.isEmpty == true {
            env["TERM_PROGRAM_VERSION"] = "1.1.2"
        }
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true {
            env["LANG"] = "en_US.UTF-8"
        }
        if env["HOME"] == nil || env["HOME"]?.isEmpty == true {
            env["HOME"] = NSHomeDirectory()
        }

        // Ensure standard Homebrew & system paths are present when spawned from a GUI bundle.
        let standardPaths = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        var pathParts = existingPath.split(separator: ":").map(String.init)
        for std in standardPaths where !pathParts.contains(std) {
            pathParts.append(std)
        }
        env["PATH"] = pathParts.joined(separator: ":")

        // Apply authoritative session identity & shell AFTER merging custom env so nested
        // `macssh new` calls cannot overwrite the new session's metadata.
        env["SHELL"] = shellPath
        env["MACSSH_SESSION_ID"] = String(shortID)
        env["MACSSH_SESSION_KEY"] = sessionKey

        return env
    }

    private static func resolveCommand(
        command: [String]?,
        shellPath: String,
        pathEnv: String?
    ) -> (executable: String, argv: [String]) {
        guard let command, !command.isEmpty else {
            return (shellPath, [shellPath, "-l"])
        }
        if command.count == 1 {
            let single = command[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if !single.isEmpty,
               let resolved = resolveExecutableInPath(single, pathEnv: pathEnv) {
                return (resolved, [resolved])
            }
            return (shellPath, [shellPath, "-l", "-c", command[0]])
        }
        if let resolved = resolveExecutableInPath(command[0], pathEnv: pathEnv) {
            var argv = command
            argv[0] = resolved
            return (resolved, argv)
        }
        return (shellPath, [shellPath, "-l", "-c", "exec \"$@\"", "_"] + command)
    }

    private static func resolveExecutableInPath(_ name: String, pathEnv: String?) -> String? {
        if name.contains("/") {
            let expanded = (name as NSString).expandingTildeInPath
            return isExecutableRegularFile(atPath: expanded) ? expanded : nil
        }
        guard !name.contains(" ") else { return nil }
        let searchPath = pathEnv ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        for dir in searchPath.split(separator: ":") {
            let candidate = String(dir) + "/" + name
            if isExecutableRegularFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
