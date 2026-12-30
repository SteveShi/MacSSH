import Darwin
import Dispatch
import Foundation

#if canImport(MacSSHDaemonShared)
import MacSSHDaemonShared
#endif

/// Protocol implemented by attached client bridges (such as `ClientConnection`)
/// to receive streaming PTY output and process exit notifications.
protocol SessionClientBridge: AnyObject, Sendable {
    var id: UUID { get }
    var isOutputBackpressured: Bool { get }
    func sendOutput(data: Data)
    func sendSessionExit(exitCode: Int32)
    func detachBridge()
    func suspendInputReading()
    func resumeInputReading()
}

extension PTYSession {
    func makeSummary(isAttached: Bool) -> DaemonSessionSummary {
        refreshProcessMetadata(force: true)
        return DaemonSessionSummary(
            shortID: shortID,
            sessionKey: sessionKey,
            title: title,
            shellPID: childPID,
            foregroundProcessName: foregroundProcessName,
            isForegroundShell: isForegroundShell,
            columns: columns,
            rows: rows,
            isAttached: isAttached,
            currentDirectory: currentDirectory,
            createdAt: createdAt,
            attributes: attributes
        )
    }
}

/// Central registry managing all live `PTYSession` instances, target resolution,
/// streaming client attachments, and idle daemon shutdown.
/// All mutable state is strictly serialized on `queue`.
final class SessionRegistry: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.steveshi.macsshd.registry")

    private var sessions: [String: PTYSession] = [:]
    private var attachedClients: [String: [UUID: any SessionClientBridge]] = [:]
    private var nextShortID: UInt64 = 1
    private(set) var activeClientCount: Int = 0
    private var idleTimer: DispatchSourceTimer?

    var shutdownHandler: (@Sendable () -> Void)?

    var sessionCount: Int {
        sessions.count
    }

    init() {}

    // MARK: - Client Activity & Idle Shutdown

    func incrementActiveClients() {
        activeClientCount += 1
        cancelIdleTimer()
    }

    func decrementActiveClients() {
        if activeClientCount > 0 {
            activeClientCount -= 1
        }
        checkIdleShutdown()
    }

    func checkIdleShutdown() {
        if sessions.isEmpty && activeClientCount == 0 {
            if idleTimer == nil {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + DaemonProtocol.idleShutdownSeconds)
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    if self.sessions.isEmpty && self.activeClientCount == 0 {
                        if let handler = self.shutdownHandler {
                            handler()
                        } else {
                            Darwin.exit(0)
                        }
                    }
                }
                self.idleTimer = timer
                timer.resume()
            }
        } else {
            cancelIdleTimer()
        }
    }

    private func cancelIdleTimer() {
        if let timer = idleTimer {
            timer.cancel()
            self.idleTimer = nil
        }
    }

    // MARK: - Target Resolution

    /// Resolves target lookups by:
    /// 1. `shortID` (e.g. `"1"`, `"2"`)
    /// 2. Exact `sessionKey`
    /// 3. Unique `sessionKey` prefix (disabled for exact-only lookups and full UUID strings to prevent `-split` hijacking)
    /// 4. Case-insensitive `title`
    func resolveSession(target: String, exactMatchOnly: Bool = false) -> PTYSession? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if exactMatchOnly {
            return sessions[trimmed]
        }

        // 1. Exact match by shortID
        if let id = UInt64(trimmed), let session = sessions.values.first(where: { $0.shortID == id }) {
            return session
        }

        // 2. Exact match by sessionKey
        if let session = sessions[trimmed] {
            return session
        }

        // 3. Unique prefix match on sessionKey (never hijack `<UUID>-split` from a full UUID)
        if UUID(uuidString: trimmed) == nil {
            let prefixMatches = sessions.values.filter { $0.sessionKey.hasPrefix(trimmed) }
            if prefixMatches.count == 1 {
                return prefixMatches[0]
            }
        }

        // 4. Case-insensitive title match
        let titleMatches = sessions.values.filter {
            $0.title.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        if titleMatches.count == 1 {
            return titleMatches[0]
        }

        return nil
    }

    // MARK: - Session Operations

    func openOrAttach(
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
        clientBridge: (any SessionClientBridge)?,
        historyTabID: UUID? = nil,
        historyLineLimit: Int? = nil
    ) throws -> (summary: DaemonSessionSummary, replayData: Data, session: PTYSession, wasCreated: Bool) {
        let normalizedKey = sessionKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = (normalizedKey?.isEmpty == false) ? normalizedKey : nil

        // 1. Check if matching session already exists by EXACT key only (never fuzzy prefix match).
        if let key = effectiveKey, let existing = sessions[key] {
            if columns > 0 && rows > 0 {
                existing.resize(columns: columns, rows: rows)
            }
            if let attributes {
                Self.mergeBoundedAttributes(attributes, into: &existing.attributes)
            }
            if let title, !title.isEmpty {
                existing.title = title
            }
            if attachStream, let clientBridge {
                attachClient(clientBridge, to: existing.sessionKey)
            }
            cancelIdleTimer()
            let summary = existing.makeSummary(isAttached: isSessionAttached(existing.sessionKey))
            return (summary, existing.replayBuffer, existing, false)
        }

        // 2. Enforce session limit
        guard sessions.count < DaemonProtocol.maxSessions else {
            throw DaemonWireError.daemonError(
                code: "MAX_SESSIONS_EXCEEDED",
                message: "Maximum session limit reached (\(DaemonProtocol.maxSessions))."
            )
        }

        // 3. Create new session
        let shortID = nextShortID
        nextShortID += 1

        let resolvedKey = effectiveKey ?? UUID().uuidString.lowercased()
        let resolvedTitle: String
        if let title, !title.isEmpty {
            resolvedTitle = title
        } else if let firstCmd = command?.first, !firstCmd.isEmpty {
            resolvedTitle = URL(fileURLWithPath: firstCmd).lastPathComponent
        } else {
            resolvedTitle = "Terminal"
        }

        var boundedAttributes: [String: String] = [:]
        if let attributes {
            Self.mergeBoundedAttributes(attributes, into: &boundedAttributes)
        }

        let session = try PTYSession(
            shortID: shortID,
            sessionKey: resolvedKey,
            title: resolvedTitle,
            command: command,
            shell: shell,
            workingDirectory: workingDirectory,
            environment: environment,
            columns: columns,
            rows: rows,
            attributes: boundedAttributes,
            queue: queue
        )

        // Seed replayRing with the trailing slice of saved history so subsequent warm reattaches
        // preserve the restored divider and tail without re-running restore-exec or delaying shell boot.
        if command == nil, let historyTabID {
            let effectiveLimit = min(max(historyLineLimit ?? 10_000, 100), 50_000)
            if let payload = SessionHistoryFormatter.loadFormattedRestorePayload(
                tabID: historyTabID,
                lineLimit: effectiveLimit,
                useCRLF: true
            ) {
                session.seedReplayBuffer(Data(payload.utf8))
            }
        }

        session.onOutput = { [weak self] sKey, data in
            self?.handleSessionOutput(sessionKey: sKey, data: data)
        }
        session.onExit = { [weak self] sKey, exitCode in
            self?.handleSessionExit(sessionKey: sKey, exitCode: exitCode)
        }
        session.onInputDrained = { [weak self] sKey in
            self?.updateInputFlowControl(for: sKey)
        }

        sessions[resolvedKey] = session
        session.start()

        if attachStream, let clientBridge {
            attachClient(clientBridge, to: resolvedKey)
        }

        cancelIdleTimer()
        let summary = session.makeSummary(isAttached: isSessionAttached(resolvedKey))
        // Return empty replayData on cold creation: BridgeRunner writes full history directly to
        // STDOUT_FILENO while the shell initializes in parallel.
        return (summary, Data(), session, true)
    }

    func listSummaries() -> [DaemonSessionSummary] {
        sessions.values
            .sorted { $0.shortID < $1.shortID }
            .map { $0.makeSummary(isAttached: isSessionAttached($0.sessionKey)) }
    }

    func captureSnapshot(target: String) throws -> (summary: DaemonSessionSummary, replayData: Data, columns: UInt16, rows: UInt16) {
        guard let session = resolveSession(target: target) else {
            throw DaemonWireError.daemonError(code: "SESSION_NOT_FOUND", message: "Session '\(target)' not found.")
        }
        let summary = session.makeSummary(isAttached: isSessionAttached(session.sessionKey))
        return (summary, session.replayBuffer, session.columns, session.rows)
    }

    func sendInput(target: String, data: Data) throws {
        guard let session = resolveSession(target: target) else {
            throw DaemonWireError.daemonError(code: "SESSION_NOT_FOUND", message: "Session '\(target)' not found.")
        }
        guard session.write(data) else {
            throw DaemonWireError.daemonError(
                code: "INPUT_WRITE_FAILED",
                message: "Failed to write input to session '\(target)': buffer full or session closed."
            )
        }
    }

    func closeSession(target: String, exactMatchOnly: Bool = false) throws {
        guard let session = resolveSession(target: target, exactMatchOnly: exactMatchOnly) else {
            throw DaemonWireError.daemonError(code: "SESSION_NOT_FOUND", message: "Session '\(target)' not found.")
        }
        session.terminate()
    }

    func detachSession(target: String, exactMatchOnly: Bool = false) throws {
        guard let session = resolveSession(target: target, exactMatchOnly: exactMatchOnly) else {
            throw DaemonWireError.daemonError(code: "SESSION_NOT_FOUND", message: "Session '\(target)' not found.")
        }
        if let bridges = attachedClients.removeValue(forKey: session.sessionKey) {
            for bridge in bridges.values {
                bridge.detachBridge()
            }
        }
        updateReadFlowControl(for: session.sessionKey)
    }

    func setAttributes(target: String, attributes: [String: String], exactMatchOnly: Bool = false) throws {
        guard let session = resolveSession(target: target, exactMatchOnly: exactMatchOnly) else {
            throw DaemonWireError.daemonError(code: "SESSION_NOT_FOUND", message: "Session '\(target)' not found.")
        }
        Self.mergeBoundedAttributes(attributes, into: &session.attributes)
        if let updatedTitle = session.attributes["title"], !updatedTitle.isEmpty {
            session.title = updatedTitle
        }
    }

    private static func mergeBoundedAttributes(_ incoming: [String: String], into target: inout [String: String]) {
        for (rawKey, rawValue) in incoming {
            let key = truncateUTF8(rawKey, maxBytes: DaemonProtocol.maxAttributeKeyByteCount)
            guard !key.isEmpty else { continue }
            if target[key] == nil && target.count >= DaemonProtocol.maxAttributeCount {
                continue
            }
            target[key] = truncateUTF8(rawValue, maxBytes: DaemonProtocol.maxAttributeValueByteCount)
        }
    }

    private static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
        guard string.utf8.count > maxBytes else { return string }
        let utf8 = string.utf8
        var end = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while end > utf8.startIndex && (utf8[end] & 0xC0) == 0x80 {
            end = utf8.index(before: end)
        }
        return String(string[..<end])
    }

    func writeInput(to sessionKey: String, data: Data) {
        guard let session = sessions[sessionKey] else { return }
        session.write(data)
        if session.isInputBackpressured {
            updateInputFlowControl(for: sessionKey)
        }
    }

    func resize(sessionKey: String, columns: UInt16, rows: UInt16, widthPx: UInt16 = 0, heightPx: UInt16 = 0) {
        guard let session = sessions[sessionKey] else { return }
        session.resize(columns: columns, rows: rows, widthPx: widthPx, heightPx: heightPx)
    }

    func redraw(sessionKey: String) {
        guard let session = sessions[sessionKey] else { return }
        session.redrawForeground()
    }

    // MARK: - Streaming Bridge Attachments

    func isSessionAttached(_ sessionKey: String) -> Bool {
        guard let bridges = attachedClients[sessionKey] else { return false }
        return !bridges.isEmpty
    }

    func attachClient(_ bridge: any SessionClientBridge, to sessionKey: String) {
        if attachedClients[sessionKey] == nil {
            attachedClients[sessionKey] = [:]
        }
        attachedClients[sessionKey]?[bridge.id] = bridge
        updateReadFlowControl(for: sessionKey)
        updateInputFlowControl(for: sessionKey)
    }

    func updateInputFlowControl(for sessionKey: String) {
        guard let session = sessions[sessionKey],
              let bridges = attachedClients[sessionKey] else { return }
        let shouldPause = session.isInputBackpressured
        for bridge in bridges.values {
            if shouldPause {
                bridge.suspendInputReading()
            } else {
                bridge.resumeInputReading()
            }
        }
    }

    func detachClient(id: UUID, from sessionKey: String) {
        attachedClients[sessionKey]?.removeValue(forKey: id)
        if attachedClients[sessionKey]?.isEmpty == true {
            attachedClients.removeValue(forKey: sessionKey)
        }
        updateReadFlowControl(for: sessionKey)
    }

    func updateReadFlowControl(for sessionKey: String) {
        guard let session = sessions[sessionKey] else { return }
        let shouldPause: Bool
        if let bridges = attachedClients[sessionKey], !bridges.isEmpty {
            // Only pause PTY reading when ALL attached clients are backpressured so one slow/wedged
            // client never freezes healthy clients or the child process.
            shouldPause = bridges.values.allSatisfy { $0.isOutputBackpressured }
        } else {
            shouldPause = false
        }
        if shouldPause {
            session.suspendReading()
        } else {
            session.resumeReading()
        }
    }

    func terminateAll() {
        for session in sessions.values {
            session.terminate()
        }
        for bridges in attachedClients.values {
            for bridge in bridges.values {
                bridge.detachBridge()
            }
        }
        sessions.removeAll()
        attachedClients.removeAll()
    }

    // MARK: - Private Callbacks

    private func handleSessionOutput(sessionKey: String, data: Data) {
        guard let bridges = attachedClients[sessionKey], !bridges.isEmpty else { return }
        for bridge in Array(bridges.values) {
            bridge.sendOutput(data: data)
        }
        updateReadFlowControl(for: sessionKey)
    }

    private func handleSessionExit(sessionKey: String, exitCode: Int32) {
        if let bridges = attachedClients.removeValue(forKey: sessionKey) {
            for bridge in bridges.values {
                bridge.sendSessionExit(exitCode: exitCode)
            }
        }
        sessions.removeValue(forKey: sessionKey)
        checkIdleShutdown()
    }
}
