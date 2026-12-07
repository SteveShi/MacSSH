import SwiftUI

// MARK: - SSH Remote Terminal Status Bar

@MainActor
struct TerminalStatusBar: View {
    let connection: SSHConnection
    let status: TerminalSessionViewModel.Status
    let metrics: SystemMetrics
    let connectedAt: Date?
    var isDarkMode: Bool = true
    var isTerminalRunning: Bool = false
    var programStatusStore: TerminalProgramStatusStore? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            HStack(spacing: 8) {
                // Left: Status dot + user@host + state/duration
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 5.5, height: 5.5)

                    Text("\(connection.username)@\(connection.host)")
                        .foregroundStyle(Color.secondary)

                    Text(stateText(now: context.date))
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                if let store = programStatusStore, store.hasVisibleStatusBarContent {
                    ProgramStatusBarItemView(store: store)
                    Spacer()
                }

                // Right: CPU / Mem / Disk / Clock
                if status == .connected {
                    Text("CPU \(cpuText)")
                        .foregroundStyle(.secondary)
                    separatorDot
                    Text("\(String(localized: "Memory")) \(memText)")
                        .foregroundStyle(.secondary)
                    separatorDot
                    Text("\(String(localized: "Disk")) \(diskText)")
                        .foregroundStyle(.secondary)
                    separatorDot
                }

                Text(context.date.formatted(date: .omitted, time: .standard))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(
                Capsule()
                    .fill(isDarkMode ? Color(white: 0.12).opacity(0.92) : Color.white.opacity(0.88))
                    .overlay(
                        Capsule().stroke(
                            isDarkMode ? Color.white.opacity(0.08) : Color(red: 215.0 / 255.0, green: 210.0 / 255.0, blue: 200.0 / 255.0),
                            lineWidth: 0.8
                        )
                    )
                    .shadow(
                        color: isDarkMode ? Color.black.opacity(0.25) : Color.black.opacity(0.08),
                        radius: 6,
                        y: 2
                    )
            )
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    // MARK: - Helpers

    private var separatorDot: some View {
        Text("·").foregroundStyle(.quaternary)
    }

    private var statusColor: Color {
        if isTerminalRunning {
            switch status {
            case .connected: Color(red: 0.2, green: 0.85, blue: 0.4)
            case .connecting: Color(red: 0.2, green: 0.85, blue: 0.4)
            case .failed: Color.orange
            case .idle: Color(red: 0.2, green: 0.85, blue: 0.4)
            }
        } else {
            switch status {
            case .connected: Color(red: 0.2, green: 0.85, blue: 0.4)
            case .connecting: Color.yellow
            case .failed: Color.red
            case .idle: Color.secondary.opacity(0.5)
            }
        }
    }

    private func stateText(now: Date) -> String {
        if isTerminalRunning {
            let duration: String
            if let start = connectedAt {
                duration = " \(durationString(from: start, to: now))"
            } else {
                duration = ""
            }

            switch status {
            case .connected:
                return "\(String(localized: "已连接"))\(duration)"
            case .connecting:
                return "\(String(localized: "已连接"))\(duration) (\(String(localized: "监控同步中…")))"
            case .failed(let reason):
                return "\(String(localized: "终端已连接"))\(duration) (\(String(localized: "监控未就绪")): \(reason))"
            case .idle:
                return "\(String(localized: "已连接"))\(duration)"
            }
        } else {
            switch status {
            case .idle: return String(localized: "未连接")
            case .connecting: return String(localized: "连接中…")
            case .connected:
                guard let start = connectedAt else { return String(localized: "已连接") }
                return "\(String(localized: "已连接")) \(durationString(from: start, to: now))"
            case .failed(let reason):
                return "\(String(localized: "连接失败")): \(reason)"
            }
        }
    }

    private var cpuText: String {
        if metrics.cpuUsage > 0 && metrics.cpuUsage < 1.0 {
            return String(format: "%.1f%%", metrics.cpuUsage)
        }
        return String(format: "%.0f%%", metrics.cpuUsage)
    }

    private var memText: String {
        guard metrics.memoryTotalBytes > 0 else { return "—" }
        let pct = Double(metrics.memoryUsedBytes) / Double(metrics.memoryTotalBytes) * 100
        return String(format: "%.0f%%", pct)
    }

    private var diskText: String {
        guard metrics.diskTotalBytes > 0 else { return "—" }
        let pct = Double(metrics.diskUsedBytes) / Double(metrics.diskTotalBytes) * 100
        return String(format: "%.0f%%", pct)
    }

    private func durationString(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Local Terminal Status Bar (Berth Parity)

@MainActor
struct LocalTerminalStatusBar: View {
    enum StatusDotKind: Equatable, Sendable {
        case running
        case exitedClean
        case exitedError
    }

    let tab: LocalTerminalTab
    var isDarkMode: Bool = true
    @State private var shellName: String = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh").lastPathComponent

    static func statusDotKind(isProcessExited: Bool, exitCode: Int32?) -> StatusDotKind {
        guard isProcessExited else { return .running }
        return (exitCode ?? 0) != 0 ? .exitedError : .exitedClean
    }

    private var statusDotColor: Color {
        switch Self.statusDotKind(isProcessExited: tab.isProcessExited, exitCode: tab.exitCode) {
        case .running:
            return Color(red: 0.2, green: 0.85, blue: 0.4)
        case .exitedError:
            return Color.red
        case .exitedClean:
            return Color.secondary.opacity(0.5)
        }
    }

    private func statusText(now: Date) -> String {
        if !tab.isProcessExited {
            return "\(String(localized: "Connected")) \(durationString(from: tab.connectedAt, to: now))"
        }
        if let code = tab.exitCode, code != 0 {
            return String(localized: "Exited (code \(code))")
        }
        return String(localized: "Exited")
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            HStack(spacing: 8) {
                // Left: Status dot + shell name + daemon indicator + state/restart
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 5.5, height: 5.5)

                    Text(shellName)
                        .foregroundStyle(Color.secondary)

                    if tab.isDaemonBacked {
                        Image(systemName: "bolt.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .help(String(localized: "Persistent session managed by macsshd"))
                    }

                    Text(statusText(now: context.date))
                        .foregroundStyle(tab.isProcessExited && (tab.exitCode ?? 0) != 0 ? AnyShapeStyle(Color.red.opacity(0.85)) : AnyShapeStyle(.tertiary))

                    if tab.isProcessExited {
                        Button {
                            tab.restart()
                        } label: {
                            Label(String(localized: "Restart"), systemImage: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(String(localized: "Restart local shell session"))
                    }
                }

                Spacer()

                if tab.programStatusStore.hasVisibleStatusBarContent {
                    ProgramStatusBarItemView(store: tab.programStatusStore)
                    Spacer()
                }

                // Right: Clock
                Text(context.date.formatted(date: .omitted, time: .standard))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11, design: .monospaced))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 28)
            .background(
                Capsule()
                    .fill(isDarkMode ? Color(white: 0.12).opacity(0.92) : Color.white.opacity(0.88))
                    .overlay(
                        Capsule().stroke(
                            isDarkMode ? Color.white.opacity(0.08) : Color(red: 215.0 / 255.0, green: 210.0 / 255.0, blue: 200.0 / 255.0),
                            lineWidth: 0.8
                        )
                    )
                    .shadow(
                        color: isDarkMode ? Color.black.opacity(0.25) : Color.black.opacity(0.08),
                        radius: 6,
                        y: 2
                    )
            )
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .task(id: "\(tab.id.uuidString)-\(tab.connectedAt.timeIntervalSince1970)") {
            while !Task.isCancelled {
                if tab.isProcessExited { break }
                let snapshot = await LocalProcessMonitor.shared.refreshProcessSnapshot(for: tab)
                if let name = snapshot.processName, !name.isEmpty {
                    shellName = name
                }
                tab.recordProcessLiveness(isAlive: snapshot.isAlive)
                if tab.isProcessExited { break }
                let intervalNs: UInt64 = tab.hasObservedLiveProcess ? 2_500_000_000 : 400_000_000
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    private func durationString(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Asynchronous Local Process Monitor

struct LocalProcessSnapshot: Equatable, Sendable {
    let processName: String?
    let isAlive: Bool
}

/// Monitors the foreground process and liveness of local terminal tabs on a background thread.
/// Caches resolved names so the main thread (and SwiftUI TimelineView) is NEVER blocked
/// by `sysctl(KERN_PROC_ALL)` during keystrokes, command executions, or screen clears.
@MainActor
final class LocalProcessMonitor {
    static let shared = LocalProcessMonitor()

    private static let queryQueue = DispatchQueue(label: "com.steveshi.macssh.process-monitor", qos: .utility)

    private struct CacheEntry {
        let snapshot: LocalProcessSnapshot
        let sessionStartedAt: Date
        let queriedAt: Date
    }

    private var cache: [UUID: CacheEntry] = [:]

    func refreshProcessSnapshot(for tab: LocalTerminalTab) async -> LocalProcessSnapshot {
        let id = tab.id
        let now = Date()

        // Evict stale closed-tab entries periodically so cache does not grow unboundedly.
        if cache.count > 32 {
            let cutoff = now.addingTimeInterval(-300)
            cache = cache.filter { $0.value.queriedAt >= cutoff }
        }

        if let cached = cache[id],
           cached.sessionStartedAt == tab.connectedAt,
           tab.hasObservedLiveProcess,
           now.timeIntervalSince(cached.queriedAt) < 2.0 {
            return cached.snapshot
        }

        let ptyPid = tab.surfaceView.ptyPID
        let fgPid = tab.surfaceView.foregroundProcessID
        let hasObservedLive = tab.hasObservedLiveProcess
        let sessionKey = tab.isDaemonBacked ? tab.id.uuidString : nil

        let snapshot: LocalProcessSnapshot = await withCheckedContinuation { continuation in
            Self.queryQueue.async {
                let procs = Self.allProcesses()
                let daemonLookup: (() -> String?)? = sessionKey.map { key in
                    {
                        if let response = try? UnixSocketWire.sendOneShotRequest(.listSessions, autostart: false),
                           case .sessionList(let sessions) = response,
                           let target = sessions.first(where: { $0.sessionKey == key }),
                           !target.foregroundProcessName.isEmpty {
                            return target.foregroundProcessName
                        }
                        return nil
                    }
                }
                let result = Self.resolveProcessSnapshot(
                    ptyPid: ptyPid,
                    foregroundPid: fgPid,
                    hasObservedLiveProcess: hasObservedLive,
                    procs: procs,
                    daemonForegroundLookup: daemonLookup
                )
                continuation.resume(returning: result)
            }
        }

        self.cache[id] = CacheEntry(
            snapshot: snapshot,
            sessionStartedAt: tab.connectedAt,
            queriedAt: Date()
        )
        return snapshot
    }

    struct ProcEntry: Sendable {
        let pid: pid_t
        let ppid: pid_t
        let start: TimeInterval
        let name: String?
    }

    private nonisolated static let wrapperProcessNames: Set<String> = [
        "login", "macssh-cli"
    ]

    private nonisolated static func normalizedProcessName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.hasPrefix("-") ? String(raw.dropFirst()) : raw
        let base = URL(fileURLWithPath: trimmed).lastPathComponent
        return base.isEmpty ? nil : base
    }

    nonisolated static func resolveProcessSnapshot(
        ptyPid: pid_t?,
        foregroundPid: pid_t?,
        hasObservedLiveProcess: Bool,
        procs: [ProcEntry],
        daemonForegroundLookup: (() -> String?)? = nil
    ) -> LocalProcessSnapshot {
        if let ptyPid, ptyPid > 0 {
            guard !procs.isEmpty else {
                return LocalProcessSnapshot(processName: nil, isAlive: hasObservedLiveProcess)
            }
            guard var current = procs.first(where: { $0.pid == ptyPid }) else {
                return LocalProcessSnapshot(processName: nil, isAlive: false)
            }

            if let foregroundPid, foregroundPid > 0,
               let fgNode = procs.first(where: { $0.pid == foregroundPid }),
               let fgName = normalizedProcessName(fgNode.name),
               !wrapperProcessNames.contains(fgName) {
                return LocalProcessSnapshot(processName: fgName, isAlive: true)
            }

            var depth = 0
            while depth < 16 {
                if let currentName = normalizedProcessName(current.name),
                   currentName == "macssh-cli" || currentName == "macsshd" {
                    break
                }
                guard let newest = procs
                    .filter({ $0.ppid == current.pid })
                    .max(by: { $0.start < $1.start }) else { break }
                current = newest
                depth += 1
            }

            guard let name = normalizedProcessName(current.name) else {
                return LocalProcessSnapshot(processName: nil, isAlive: true)
            }

            if name == "macssh-cli" || name == "macsshd" {
                if let daemonName = daemonForegroundLookup?(), !daemonName.isEmpty {
                    return LocalProcessSnapshot(processName: daemonName, isAlive: true)
                }
                return LocalProcessSnapshot(processName: nil, isAlive: true)
            }

            if name == "login" {
                return LocalProcessSnapshot(processName: nil, isAlive: true)
            }

            return LocalProcessSnapshot(processName: name, isAlive: true)
        }

        // ptyPid == nil: either still spawning, or Ghostty cleaned up after exit.
        if hasObservedLiveProcess {
            if let daemonName = daemonForegroundLookup?(), !daemonName.isEmpty {
                return LocalProcessSnapshot(processName: daemonName, isAlive: true)
            }
            return LocalProcessSnapshot(processName: nil, isAlive: false)
        }

        return LocalProcessSnapshot(processName: nil, isAlive: false)
    }

    private nonisolated static func allProcesses() -> [ProcEntry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        var count = size / stride + 16
        for _ in 0..<4 {
            var buffer = [kinfo_proc](repeating: kinfo_proc(), count: count)
            var newSize = count * stride
            guard sysctl(&mib, 3, &buffer, &newSize, nil, 0) == 0 else { return [] }
            let actual = newSize / stride
            if actual <= count {
                return buffer.prefix(actual).map { kp in
                    ProcEntry(
                        pid: pid_t(kp.kp_proc.p_pid),
                        ppid: pid_t(kp.kp_eproc.e_ppid),
                        start: TimeInterval(kp.kp_proc.p_starttime.tv_sec)
                            + TimeInterval(kp.kp_proc.p_starttime.tv_usec) / 1_000_000,
                        name: withUnsafeBytes(of: kp.kp_proc.p_comm) {
                            $0.baseAddress.map { String(cString: $0.assumingMemoryBound(to: CChar.self)) }
                        }
                    )
                }
            }
            count = actual + 16
        }
        return []
    }
}
