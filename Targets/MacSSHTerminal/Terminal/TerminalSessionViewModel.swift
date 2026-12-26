import Foundation
import Observation
import os
import SSH2Kit

@MainActor
@Observable
final class TerminalSessionViewModel {
    enum Status: Equatable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    struct HostKeyPrompt: Identifiable {
        let id = UUID()
        let host: String
        let status: HostKeyStatus
    }

    var connection: SSHConnection
    private let session: SSHSession
    let sftpService: SFTPService
    let sftpViewModel: SFTPViewModel

    var status: Status = .idle
    var password: String = ""
    var rememberPassword: Bool = false
    var usePublicKey: Bool = false
    var keyPath: String = ""
    var hostKeyPrompt: HostKeyPrompt?
    /// Incremented/set once host key verification has succeeded so `TerminalView` can safely start the Ghostty SSH PTY.
    var hostKeyVerifiedToken: UUID? = nil
    var connectedAt: Date? = nil

    var metrics: SystemMetrics = SystemMetrics()
    private let monitorTaskHolder = TaskHolder()
    private let connectTaskHolder = TaskHolder()
    private let forceRefreshTaskHolder = TaskHolder()
    private var disconnectTask: Task<Void, Never>?
    var appModel: AppModel? = nil
    var settings: AppSettings? = nil
    private var reconnectAttempts: Int = 0
    private let maxReconnectAttempts: Int = 3
    private var reconnectTask: Task<Void, Never>?
    private(set) var isMonitoringVisible: Bool = false
    private var lastCpuTicks: (idle: UInt64, total: UInt64)? = nil
    private var lastNetBytes: (rx: UInt64, tx: UInt64)? = nil
    private var lastPollTime: Date = Date()

    private static let monitorLogger = Logger(subsystem: "com.steveshi.macssh", category: "TerminalMonitor")

    nonisolated static let monitorScript = #"""
    LC_ALL=C
    export LC_ALL
    OS_NAME=$([ -f /etc/os-release ] && ( . /etc/os-release && echo "$PRETTY_NAME" ) || uname -s)
    OS_ARCH=$(uname -m)
    echo "OS: ${OS_NAME} (${OS_ARCH})"
    if [ -f /proc/uptime ]; then
        echo "Uptime: $(cut -d. -f1 /proc/uptime)"
    elif sysctl -n kern.boottime >/dev/null 2>&1; then
        BOOT_SEC=$(sysctl -n kern.boottime | sed -n 's/.*sec = \([0-9]*\).*/\1/p')
        NOW_SEC=$(date +%s)
        if [ -n "$BOOT_SEC" ] && [ "$NOW_SEC" -ge "$BOOT_SEC" ] 2>/dev/null; then
            echo "Uptime: $((NOW_SEC - BOOT_SEC))"
        else
            echo "Uptime: 0"
        fi
    else
        echo "Uptime: 0"
    fi
    if [ -f /proc/cpuinfo ]; then
        CPU_BRAND=$(grep -m1 '^model name[[:space:]]*:' /proc/cpuinfo | cut -d: -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        if [ -z "$CPU_BRAND" ]; then
            if command -v lscpu >/dev/null 2>&1; then
                CPU_BRAND=$(lscpu 2>/dev/null | awk '/^Model name[ \t]*:/ { sub(/^[^:]*:[ \t]*/, ""); sub(/[ \t]+$/, ""); if ($0 != "" && $0 != "-" && tolower($0) != "unknown" && !seen[$0]++) out = (out ? out " / " : "") $0 } END { print out }')
            fi
            CPU_ARM_IDS=$(awk '/^CPU implementer[ \t]*:/ { sub(/^[^:]*:[ \t]*/, ""); sub(/[ \t]+$/, ""); impl = $0 } /^CPU part[ \t]*:/ { sub(/^[^:]*:[ \t]*/, ""); sub(/[ \t]+$/, ""); if (impl != "" && $0 != "") { k = impl ":" $0; if (!seen[k]++) out = (out ? out " " : "") k } } END { print out }' /proc/cpuinfo)
            [ -n "$CPU_ARM_IDS" ] && echo "CPU_ARM_IDs: ${CPU_ARM_IDS}"
            if [ -r /proc/device-tree/compatible ]; then
                CPU_DT_COMPAT=$(tr '\000' ';' < /proc/device-tree/compatible 2>/dev/null)
            elif [ -r /sys/firmware/devicetree/base/compatible ]; then
                CPU_DT_COMPAT=$(tr '\000' ';' < /sys/firmware/devicetree/base/compatible 2>/dev/null)
            fi
            [ -n "$CPU_DT_COMPAT" ] && echo "CPU_DT_Compat: ${CPU_DT_COMPAT}"
            if [ -r /sys/devices/soc0/soc_id ]; then
                CPU_SOC_ID=$(tr -d '\000\r\n' < /sys/devices/soc0/soc_id 2>/dev/null)
                [ -n "$CPU_SOC_ID" ] && echo "CPU_SoC_ID: ${CPU_SOC_ID}"
            fi
            CPU_HW=$(grep -m1 '^Hardware[[:space:]]*:' /proc/cpuinfo | cut -d: -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
            [ -n "$CPU_HW" ] && echo "CPU_Hardware: ${CPU_HW}"
            if [ -r /proc/device-tree/model ]; then
                CPU_BOARD=$(tr -d '\000\r\n' < /proc/device-tree/model 2>/dev/null)
            elif [ -r /sys/firmware/devicetree/base/model ]; then
                CPU_BOARD=$(tr -d '\000\r\n' < /sys/firmware/devicetree/base/model 2>/dev/null)
            else
                CPU_BOARD=$(grep -m1 '^Model[[:space:]]*:' /proc/cpuinfo | cut -d: -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
            fi
            [ -n "$CPU_BOARD" ] && echo "CPU_Board: ${CPU_BOARD}"
        fi
    else
        CPU_BRAND=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || uname -m)
    fi
    echo "CPU_Model: ${CPU_BRAND}"
    echo "CPU_Cores: $(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)"
    if [ -f /proc/meminfo ]; then
        echo "Mem_Total: $(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
        echo "Mem_Free: $(awk '/^MemFree:/ {print $2}' /proc/meminfo)"
        MEM_AVAIL=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
        echo "Mem_Available: ${MEM_AVAIL:-0}"
        echo "Buffers: $(awk '/^Buffers:/ {print $2}' /proc/meminfo)"
        echo "Cached: $(awk '/^Cached:/ {print $2}' /proc/meminfo)"
        echo "Swap_Total: $(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)"
        echo "Swap_Free: $(awk '/^SwapFree:/ {print $2}' /proc/meminfo)"
    elif command -v vm_stat >/dev/null 2>&1; then
        MEM_SIZE=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
        PAGE_SIZE=$(sysctl -n hw.pagesize 2>/dev/null || echo 4096)
        VM_OUT=$(vm_stat)
        PAGES_FREE=$(echo "$VM_OUT" | awk '/Pages free:/ {gsub(/\./,"",$3); print $3}')
        PAGES_INACTIVE=$(echo "$VM_OUT" | awk '/Pages inactive:/ {gsub(/\./,"",$3); print $3}')
        PAGES_SPEC=$(echo "$VM_OUT" | awk '/Pages speculative:/ {gsub(/\./,"",$3); print $3}')
        AVAIL_PAGES=$(( ${PAGES_FREE:-0} + ${PAGES_INACTIVE:-0} + ${PAGES_SPEC:-0} ))
        echo "Mem_Total: $((MEM_SIZE / 1024))"
        echo "Mem_Free: $(( (${PAGES_FREE:-0} * PAGE_SIZE) / 1024 ))"
        echo "Mem_Available: $(( (AVAIL_PAGES * PAGE_SIZE) / 1024 ))"
        echo "Buffers: 0"
        echo "Cached: 0"
        echo "Swap_Total: 0"
        echo "Swap_Free: 0"
    else
        echo "Mem_Total: 0"
        echo "Mem_Free: 0"
        echo "Mem_Available: 0"
        echo "Buffers: 0"
        echo "Cached: 0"
        echo "Swap_Total: 0"
        echo "Swap_Free: 0"
    fi
    if [ -f /proc/loadavg ]; then
        echo "Load: $(cut -d' ' -f1,2,3 /proc/loadavg)"
    else
        echo "Load: $(sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | xargs || uptime | awk -F'load average' '{print $2}' | awk -F: '{print $NF}' | xargs)"
    fi
    if ps -ax >/dev/null 2>&1; then
        echo "Processes: $(ps -ax | wc -l | xargs)"
    elif ps -e >/dev/null 2>&1; then
        echo "Processes: $(ps -e | wc -l | xargs)"
    elif ps >/dev/null 2>&1; then
        echo "Processes: $(ps | wc -l | xargs)"
    else
        echo "Processes: 0"
    fi
    echo "Disk: $({ df -Pk / 2>/dev/null || df -k / 2>/dev/null; } | tail -n 1 | awk 'NF >= 5 {printf "%.0f %.0f\n", $(NF-4)*1024, $(NF-3)*1024}')"
    if [ -f /proc/net/dev ]; then
        echo "Net_Dev: $(tail -n +3 /proc/net/dev | awk '{ sub(/^[ \t]+/, ""); split($0, a, /[: \t]+/); if (a[1] != "" && a[1] != "lo") { rx += a[2]; tx += a[10] } } END { printf "%.0f %.0f\n", rx+0, tx+0 }')"
    else
        echo "Net_Dev: 0 0"
    fi
    if [ -f /proc/stat ]; then
        echo "CPU_Stat: $(grep -m1 '^cpu ' /proc/stat)"
    else
        CPU_P=$(ps -A -o %cpu 2>/dev/null | awk '{s+=$1} END {print s+0}')
        echo "CPU_Fallback: ${CPU_P:-0}"
    fi
    """#

    init(connection: SSHConnection) {
        self.connection = connection
        self.session = SSHSession()
        self.sftpService = SFTPService(session: self.session)
        self.sftpViewModel = SFTPViewModel(service: self.sftpService)
        reloadCredentialsFromConnection()
    }

    /// Updates connection metadata and reloads credentials (used when editing an existing host).
    func updateConnection(_ updated: SSHConnection) {
        self.connection = updated
        reloadCredentialsFromConnection()
    }

    private func reloadCredentialsFromConnection() {
        let account = connection.keychainAccount
        if let stored = KeychainStore.loadPassword(account: account) {
            self.password = stored
            self.rememberPassword = true
        } else {
            self.password = ""
            self.rememberPassword = false
        }

        self.usePublicKey = connection.usePublicKey
        if connection.usePublicKey {
            if let customKey = connection.keyPath, !customKey.isEmpty {
                self.keyPath = customKey
            } else if let defaultKey = connection.defaultKeyPath {
                self.keyPath = defaultKey
            } else {
                self.keyPath = ""
            }
        } else if self.password.isEmpty, let defaultKey = connection.defaultKeyPath {
            self.keyPath = defaultKey
        } else {
            self.keyPath = ""
        }
    }

    func setMonitoringVisible(_ visible: Bool) {
        isMonitoringVisible = visible
        if visible, status == .connected, monitorTaskHolder.task == nil {
            startMonitoring()
        } else if !visible {
            monitorTaskHolder.cancel()
        }
    }

    func reconnect() {
        disconnect()
        connect()
    }

    func cancelHostKeyPrompt() {
        hostKeyPrompt = nil
        hostKeyVerifiedToken = nil
        disconnect()
    }

    deinit {
        let activeSession = self.session
        Task.detached {
            await activeSession.disconnect()
        }
    }

    func connect() {
        guard status != .connected else { return }
        reloadCredentialsFromConnection()
        connectTaskHolder.cancel()
        session.cancelActiveOperation()
        hostKeyVerifiedToken = nil
        status = .connecting

        let auth = makeAuth()
        let pendingDisconnect = disconnectTask
        disconnectTask = nil

        connectTaskHolder.task = Task { [weak self] in
            guard let self else { return }
            await pendingDisconnect?.value
            if Task.isCancelled { return }
            do {
                _ = try await self.session.connect(
                    host: self.connection.host,
                    port: self.connection.port,
                    username: self.connection.username,
                    auth: auth,
                    openShell: false,
                    allowAgentFallback: true
                )
                if Task.isCancelled { return }
                self.onConnectedSuccessfully(auth: auth, persistPassword: true)
            } catch let error as SSHError {
                if Task.isCancelled { return }
                switch error {
                case .hostKeyNotTrusted(let status):
                    // SECURITY: never auto-accept. Surface the prompt with fingerprint and wait
                    // for an explicit user decision before starting Ghostty SSH PTY.
                    self.hostKeyPrompt = HostKeyPrompt(host: self.connection.host, status: status)
                case .authFailed:
                    if await self.tryDefaultKeyFallbackAfterPasswordFailure(auth: auth, error: error) {
                        return
                    }
                    // Host key succeeded (otherwise we would have received .hostKeyNotTrusted).
                    // Allow interactive Ghostty SSH PTY so user can enter interactive password/passphrase/2FA.
                    self.hostKeyVerifiedToken = UUID()
                    self.handleConnectionFailure(errorDescription: error.localizedDescription, allowsAutoReconnect: false)
                default:
                    self.handleConnectionFailure(errorDescription: error.localizedDescription, allowsAutoReconnect: true)
                }
            } catch {
                if Task.isCancelled { return }
                self.handleConnectionFailure(errorDescription: error.localizedDescription, allowsAutoReconnect: true)
            }
        }
    }

    private func onConnectedSuccessfully(auth: SSHAuth, persistPassword: Bool) {
        self.hostKeyPrompt = nil
        self.status = .connected
        self.connectedAt = Date()
        self.reconnectAttempts = 0
        self.reconnectTask?.cancel()
        if persistPassword {
            self.handlePasswordPersistence(auth)
        }
        self.appModel?.recordHistory(for: self.connection.id, isSuccess: true)
        self.hostKeyVerifiedToken = UUID()
        if self.isMonitoringVisible {
            self.startMonitoring()
        }
        self.sftpViewModel.refresh()
    }

    private func handleConnectionFailure(errorDescription: String, allowsAutoReconnect: Bool = true) {
        let isTerminalActive = appModel?.openTabs.first(where: { $0.connection.id == connection.id })?.isTerminalActive ?? false
        if !isTerminalActive {
            self.appModel?.recordHistory(for: self.connection.id, isSuccess: false)
        }
        self.status = .failed(errorDescription)

        let shouldAutoReconnect = (settings?.autoReconnect ?? AppSettings().autoReconnect)
        if allowsAutoReconnect, shouldAutoReconnect, reconnectAttempts < maxReconnectAttempts {
            reconnectAttempts += 1
            reconnectTask?.cancel()
            reconnectTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.connect()
            }
        }
    }

    func trustHostKeyAndConnect() {
        guard status != .connected else { return }
        let shouldReplace: Bool
        if case .mismatch = hostKeyPrompt?.status {
            shouldReplace = true
        } else {
            shouldReplace = false
        }
        hostKeyPrompt = nil
        connectTaskHolder.cancel()
        hostKeyVerifiedToken = nil
        status = .connecting
        let auth = makeAuth()
        let pendingDisconnect = disconnectTask
        disconnectTask = nil
        connectTaskHolder.task = Task { [weak self] in
            guard let self else { return }
            await pendingDisconnect?.value
            if Task.isCancelled { return }
            do {
                _ = try await self.session.acceptHostKeyAndConnect(
                    replace: shouldReplace,
                    auth: auth,
                    openShell: false,
                    allowAgentFallback: true
                )
                if Task.isCancelled { return }
                self.onConnectedSuccessfully(auth: auth, persistPassword: true)
            } catch let error as SSHError {
                if Task.isCancelled { return }
                if await self.tryDefaultKeyFallbackAfterPasswordFailure(auth: auth, error: error) {
                    return
                }
                // Host key has been persisted to known_hosts; let interactive Ghostty PTY prompt if auth failed.
                if case .authFailed = error {
                    self.hostKeyPrompt = nil
                    self.hostKeyVerifiedToken = UUID()
                }
                self.handleConnectionFailure(errorDescription: error.localizedDescription, allowsAutoReconnect: false)
            } catch {
                if Task.isCancelled { return }
                self.handleConnectionFailure(errorDescription: error.localizedDescription, allowsAutoReconnect: true)
            }
        }
    }

    func disconnect() {
        reconnectTask?.cancel()
        reconnectAttempts = 0
        monitorTaskHolder.cancel()
        connectTaskHolder.cancel()
        forceRefreshTaskHolder.cancel()
        sftpViewModel.cancelAll()
        session.cancelActiveOperation()
        let prevDisconnect = disconnectTask
        disconnectTask = Task { [session] in
            await prevDisconnect?.value
            await session.disconnect()
        }
        status = .idle
        hostKeyVerifiedToken = nil
        connectedAt = nil
        lastCpuTicks = nil
        lastNetBytes = nil
    }

    func startMonitoring() {
        guard isMonitoringVisible, status == .connected else {
            monitorTaskHolder.cancel()
            return
        }
        let taskID = UUID()
        let holder = monitorTaskHolder
        holder.set(id: taskID, task: Task { [weak self] in
            defer { holder.clear(ifMatching: taskID) }
            var consecutiveFailures = 0

            while !Task.isCancelled {
                let params: (activeSession: SSHSession, script: String)? = {
                    guard let self, self.isMonitoringVisible, self.status == .connected else { return nil }
                    return (self.session, Self.monitorScript)
                }()

                guard let (activeSession, script) = params else { break }

                do {
                    let output = try await activeSession.executeCommand(script)
                    if Task.isCancelled { break }

                    let now = Date()
                    consecutiveFailures = 0

                    if let self {
                        let timeInterval = max(0.1, now.timeIntervalSince(self.lastPollTime))
                        self.lastPollTime = now
                        self.parseMetrics(output, timeInterval: timeInterval, prevCpu: &self.lastCpuTicks, prevNet: &self.lastNetBytes)
                    } else {
                        break
                    }
                } catch {
                    if Task.isCancelled { break }
                    consecutiveFailures += 1
                    Self.monitorLogger.error("Monitoring error (\(consecutiveFailures) consecutive): \(error.localizedDescription)")
                    if consecutiveFailures >= 3 {
                        Self.monitorLogger.error("Stopping monitoring after repeated failures")
                        if let self {
                            self.handleConnectionFailure(
                                errorDescription: error.localizedDescription,
                                allowsAutoReconnect: true
                            )
                        }
                        break
                    }
                }

                do {
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                } catch {
                    break
                }
            }
        })
    }

    func forceRefreshMetrics() {
        guard status == .connected else { return }
        forceRefreshTaskHolder.cancel()
        forceRefreshTaskHolder.task = Task { [weak self] in
            guard let self else { return }
            do {
                let output = try await self.session.executeCommand(Self.monitorScript)
                guard !Task.isCancelled else { return }
                let now = Date()
                let interval = max(0.1, now.timeIntervalSince(self.lastPollTime))
                self.lastPollTime = now
                self.parseMetrics(output, timeInterval: interval, prevCpu: &self.lastCpuTicks, prevNet: &self.lastNetBytes)
            } catch {
                if !Task.isCancelled {
                    Self.monitorLogger.error("Force refresh failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func parseMetrics(
        _ rawText: String,
        timeInterval: TimeInterval,
        prevCpu: inout (idle: UInt64, total: UInt64)?,
        prevNet: inout (rx: UInt64, tx: UInt64)?
    ) {
        self.metrics = Self.parseMetricsOutput(
            rawText,
            timeInterval: timeInterval,
            prevCpu: &prevCpu,
            prevNet: &prevNet
        )
    }

    nonisolated static func parseMetricsOutput(
        _ rawText: String,
        timeInterval: TimeInterval,
        prevCpu: inout (idle: UInt64, total: UInt64)?,
        prevNet: inout (rx: UInt64, tx: UInt64)?
    ) -> SystemMetrics {
        var parsedValues: [String: String] = [:]
        let lines = rawText.components(separatedBy: .newlines)
        for line in lines {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 {
                parsedValues[parts[0]] = parts[1]
            }
        }

        var newMetrics = SystemMetrics()

        if let os = parsedValues["OS"] {
            newMetrics.osName = os
        }

        if let uptimeStr = parsedValues["Uptime"] {
            newMetrics.uptimeSeconds = Int(uptimeStr.trimmingCharacters(in: .decimalDigits.inverted)) ?? 0
        }

        if let resolvedCPU = Self.resolveCPUModel(from: parsedValues) {
            newMetrics.cpuModel = resolvedCPU
        }

        if let cpuCoresStr = parsedValues["CPU_Cores"], let cores = Int(cpuCoresStr), cores > 0 {
            newMetrics.cpuCores = cores
        }

        if let procStr = parsedValues["Processes"], let count = Int(procStr) {
            newMetrics.processCount = count
        }

        // Load (handles both "0.10, 0.20, 0.30" and comma-decimal locales like "0,10 0,20 0,30")
        if let loadStr = parsedValues["Load"] {
            let tokens = loadStr.split(whereSeparator: { $0.isWhitespace }).map { token -> String in
                var s = String(token)
                if s.hasSuffix(",") { s.removeLast() }
                // Single comma inside a numeric token indicates comma-decimal locale.
                if s.contains(",") && !s.contains(".") {
                    s = s.replacingOccurrences(of: ",", with: ".")
                }
                return s
            }
            let components = tokens.compactMap { Double($0) }
            if components.count >= 3 {
                newMetrics.load1Min = components[0]
                newMetrics.load5Min = components[1]
                newMetrics.load15Min = components[2]
            }
        }

        let memTotalKb = UInt64(parsedValues["Mem_Total"] ?? "0") ?? 0
        let memFreeKb = UInt64(parsedValues["Mem_Free"] ?? "0") ?? 0
        let memAvailableKb = UInt64(parsedValues["Mem_Available"] ?? "0") ?? 0
        let buffersKb = UInt64(parsedValues["Buffers"] ?? "0") ?? 0
        let cachedKb = UInt64(parsedValues["Cached"] ?? "0") ?? 0

        func kbToBytesSaturating(_ kb: UInt64) -> UInt64 {
            let (bytes, overflow) = kb.multipliedReportingOverflow(by: 1024)
            return overflow ? UInt64.max : bytes
        }
        func addSaturating(_ a: UInt64, _ b: UInt64) -> UInt64 {
            let (sum, overflow) = a.addingReportingOverflow(b)
            return overflow ? UInt64.max : sum
        }

        newMetrics.memoryTotalBytes = kbToBytesSaturating(memTotalKb)
        if memAvailableKb > 0 {
            newMetrics.memoryUsedBytes = memTotalKb > memAvailableKb ? kbToBytesSaturating(memTotalKb - memAvailableKb) : 0
        } else {
            let overhead = addSaturating(addSaturating(memFreeKb, buffersKb), cachedKb)
            newMetrics.memoryUsedBytes = memTotalKb > overhead ? kbToBytesSaturating(memTotalKb - overhead) : 0
        }

        let swapTotalKb = UInt64(parsedValues["Swap_Total"] ?? "0") ?? 0
        let swapFreeKb = UInt64(parsedValues["Swap_Free"] ?? "0") ?? 0
        newMetrics.swapTotalBytes = kbToBytesSaturating(swapTotalKb)
        newMetrics.swapUsedBytes = swapTotalKb >= swapFreeKb ? kbToBytesSaturating(swapTotalKb - swapFreeKb) : 0

        if let diskStr = parsedValues["Disk"] {
            let parts = diskStr.split(separator: " ").compactMap { UInt64($0) }
            if parts.count == 2 {
                newMetrics.diskTotalBytes = parts[0]
                newMetrics.diskUsedBytes = min(parts[1], parts[0])
            }
        }

        if let netDevStr = parsedValues["Net_Dev"] {
            let parts = netDevStr.split(separator: " ").compactMap { UInt64($0) }
            if parts.count == 2 {
                let currentRx = parts[0]
                let currentTx = parts[1]
                if let prev = prevNet {
                    let deltaRx = currentRx >= prev.rx ? currentRx - prev.rx : 0
                    let deltaTx = currentTx >= prev.tx ? currentTx - prev.tx : 0
                    if timeInterval > 0 {
                        newMetrics.networkRxSpeedBytes = Double(deltaRx) / timeInterval
                        newMetrics.networkTxSpeedBytes = Double(deltaTx) / timeInterval
                    }
                }
                prevNet = (currentRx, currentTx)
            }
        }

        if let cpuStatStr = parsedValues["CPU_Stat"], !cpuStatStr.isEmpty {
            let parts = cpuStatStr.split(separator: " ").dropFirst().compactMap { UInt64($0) }
            if parts.count >= 4 {
                let user = parts[0]
                let nice = parts[1]
                let system = parts[2]
                let idle = parts[3]
                let iowait = parts.count > 4 ? parts[4] : 0
                let irq = parts.count > 5 ? parts[5] : 0
                let softirq = parts.count > 6 ? parts[6] : 0
                let steal = parts.count > 7 ? parts[7] : 0

                let totalTicks = user &+ nice &+ system &+ idle &+ iowait &+ irq &+ softirq &+ steal
                let idleTicks = idle &+ iowait

                if let prev = prevCpu {
                    let diffTotal = totalTicks > prev.total ? (totalTicks - prev.total) : 0
                    let diffIdle = idleTicks > prev.idle ? (idleTicks - prev.idle) : 0
                    if diffTotal > 0 {
                        let usedTicks = diffTotal >= diffIdle ? (diffTotal - diffIdle) : 0
                        let usage = (Double(usedTicks) / Double(diffTotal)) * 100.0
                        newMetrics.cpuUsage = min(max(usage, 0.0), 100.0)
                    } else {
                        newMetrics.cpuUsage = 0.0
                    }
                }
                prevCpu = (idle: idleTicks, total: totalTicks)
            }
        } else if let fallbackStr = parsedValues["CPU_Fallback"] {
            let normalized = fallbackStr.replacingOccurrences(of: ",", with: ".")
            if let fallbackUsage = Double(normalized) {
                let cores = Double(max(1, newMetrics.cpuCores))
                newMetrics.cpuUsage = min(max(fallbackUsage / cores, 0.0), 100.0)
            }
        }

        return newMetrics
    }

    private func tryDefaultKeyFallbackAfterPasswordFailure(
        auth: SSHAuth,
        error: SSHError
    ) async -> Bool {
        guard case .authFailed = error,
              case .password = auth,
              let defaultKey = self.connection.defaultKeyPath else {
            return false
        }
        let fallbackAuth = SSHAuth.publicKey(
            path: GhosttyTerminalView.normalizedPrivateKeyPath(defaultKey),
            passphrase: nil
        )
        do {
            _ = try await self.session.connect(
                host: self.connection.host,
                port: self.connection.port,
                username: self.connection.username,
                auth: fallbackAuth,
                openShell: false,
                allowAgentFallback: true
            )
            if Task.isCancelled { return true }
            self.onConnectedSuccessfully(auth: fallbackAuth, persistPassword: false)
            return true
        } catch {
            return false
        }
    }

    private func makeAuth() -> SSHAuth {
        if usePublicKey, !keyPath.isEmpty {
            return .publicKey(path: GhosttyTerminalView.normalizedPrivateKeyPath(keyPath), passphrase: nil)
        }
        if !password.isEmpty {
            return .password(password, remember: rememberPassword)
        }
        if !keyPath.isEmpty {
            return .publicKey(path: GhosttyTerminalView.normalizedPrivateKeyPath(keyPath), passphrase: nil)
        } else if let defaultKey = connection.defaultKeyPath {
            return .publicKey(path: GhosttyTerminalView.normalizedPrivateKeyPath(defaultKey), passphrase: nil)
        }
        return .password(password, remember: rememberPassword)
    }

    private func handlePasswordPersistence(_ auth: SSHAuth) {
        if case .password(let pwd, let remember) = auth {
            let account = connection.keychainAccount
            if remember {
                if !pwd.isEmpty && KeychainStore.loadPassword(account: account) != pwd {
                    KeychainStore.savePassword(pwd, account: account)
                }
            } else {
                KeychainStore.deletePassword(account: account)
            }
        }
    }

    // MARK: - CPU / SoC Resolution

    nonisolated static func resolveCPUModel(from parsedValues: [String: String]) -> String? {
        let coreName = cleanedMetricValue(parsedValues["CPU_Model"])
            ?? decodeARMCoreNames(from: parsedValues["CPU_ARM_IDs"])
        let socName = resolveSoCName(from: parsedValues)

        if let socName, let coreName {
            let lowerSoC = socName.lowercased()
            let lowerCore = coreName.lowercased()
            if lowerSoC.contains(lowerCore) {
                return socName
            }
            if lowerCore.contains(lowerSoC) {
                return coreName
            }
            return "\(socName) · \(coreName)"
        }
        return coreName ?? socName ?? cleanedMetricValue(parsedValues["CPU_Board"])
    }

    private nonisolated static func cleanedMetricValue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "-", trimmed.lowercased() != "unknown" else {
            return nil
        }
        return trimmed
    }

    private nonisolated static func resolveSoCName(from parsedValues: [String: String]) -> String? {
        if let dtCompat = parsedValues["CPU_DT_Compat"], !dtCompat.isEmpty {
            for rawEntry in dtCompat.split(separator: ";").reversed() {
                let entry = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !entry.isEmpty,
                      entry != "virt",
                      entry != "acpi",
                      !entry.contains("dummy-virt"),
                      !entry.contains("arm-platform"),
                      !entry.contains("simple-bus"),
                      !entry.contains("generic"),
                      !entry.contains("qemu") else {
                    continue
                }
                let pair = entry.split(separator: ",", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let vendor = String(pair[0])
                let chip = String(pair[1])
                guard !chip.isEmpty else { continue }
                if let formatted = formatVendorChip(vendor: vendor, chip: chip) {
                    return formatted
                }
            }
        }

        if let socID = cleanedMetricValue(parsedValues["CPU_SoC_ID"]) {
            let lower = socID.lowercased()
            let hexBody = lower.hasPrefix("0x") ? String(lower.dropFirst(2)) : lower
            let isHexOrNumeric = !hexBody.isEmpty && hexBody.allSatisfy { $0.isHexDigit }
            if !lower.hasPrefix("jep106:"), !isHexOrNumeric {
                return socID
            }
        }

        return cleanedMetricValue(parsedValues["CPU_Hardware"])
    }

    private nonisolated static func formatVendorChip(vendor: String, chip: String) -> String? {
        switch vendor {
        case "brcm":
            return "Broadcom \(chip.uppercased())"
        case "rockchip":
            return "Rockchip \(chip.uppercased())"
        case "allwinner":
            let cleaned = stripSunxiPrefix(chip)
            return "Allwinner \(cleaned.uppercased())"
        case "amlogic":
            return "Amlogic \(chip.uppercased())"
        case "nvidia":
            return "NVIDIA \(chip.prefix(1).uppercased())\(chip.dropFirst())"
        case "qcom":
            return "Qualcomm \(chip.uppercased())"
        case "mediatek":
            return "MediaTek \(chip.uppercased())"
        case "apple":
            return "Apple \(chip.uppercased())"
        case "fsl", "nxp":
            return "NXP \(chip.uppercased())"
        case "samsung":
            return "Samsung \(chip.uppercased())"
        case "ti":
            return "TI \(chip.uppercased())"
        case "marvell":
            return "Marvell \(chip.uppercased())"
        default:
            return nil
        }
    }

    private nonisolated static func stripSunxiPrefix(_ chip: String) -> String {
        guard chip.hasPrefix("sun"), let iIndex = chip.firstIndex(of: "i") else {
            return chip
        }
        let digits = chip[chip.index(chip.startIndex, offsetBy: 3)..<iIndex]
        let afterI = chip.index(after: iIndex)
        guard !digits.isEmpty,
              digits.allSatisfy(\.isNumber),
              afterI < chip.endIndex,
              chip[afterI] == "-" else {
            return chip
        }
        return String(chip[chip.index(after: afterI)...])
    }

    private nonisolated static func decodeARMCoreNames(from rawIDs: String?) -> String? {
        guard let rawIDs else { return nil }
        var names: [String] = []
        var seen = Set<String>()
        for token in rawIDs.split(whereSeparator: \.isWhitespace) {
            let parts = token.lowercased().split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            guard let name = armCoreName(implementer: String(parts[0]), part: String(parts[1])),
                  seen.insert(name).inserted else {
                continue
            }
            names.append(name)
        }
        return names.isEmpty ? nil : names.joined(separator: " / ")
    }

    private nonisolated static func armCoreName(implementer: String, part: String) -> String? {
        switch implementer {
        case "0x41":
            return armLtdPartNames[part]
        case "0x42":
            switch part {
            case "0x100": return "Broadcom Brahma-B53"
            case "0x516": return "Broadcom Vulcan"
            default: return nil
            }
        case "0x43":
            switch part {
            case "0x0a1": return "Cavium ThunderX"
            case "0x0af": return "Cavium ThunderX2"
            case "0x0b8": return "Marvell ThunderX3"
            default: return nil
            }
        case "0x46":
            return part == "0x001" ? "Fujitsu A64FX" : nil
        case "0x48":
            return part == "0xd01" ? "HiSilicon Kunpeng 920" : nil
        case "0x51":
            switch part {
            case "0x001": return "Qualcomm Oryon"
            case "0x800", "0xc00": return "Qualcomm Falkor"
            default: return nil
            }
        case "0x61":
            switch part {
            case "0x022", "0x023": return "Apple M1"
            case "0x024", "0x025": return "Apple M1 Pro"
            case "0x028", "0x029": return "Apple M1 Max"
            case "0x032", "0x033": return "Apple M2"
            case "0x034", "0x035": return "Apple M2 Pro"
            case "0x038", "0x039": return "Apple M2 Max"
            default: return "Apple Silicon"
            }
        case "0xc0":
            switch part {
            case "0xac3": return "Ampere-1"
            case "0xac4": return "Ampere-1A"
            default: return "Ampere"
            }
        default:
            return nil
        }
    }

    private nonisolated static let armLtdPartNames: [String: String] = [
        "0xd03": "Cortex-A53",
        "0xd04": "Cortex-A35",
        "0xd05": "Cortex-A55",
        "0xd06": "Cortex-A65",
        "0xd07": "Cortex-A57",
        "0xd08": "Cortex-A72",
        "0xd09": "Cortex-A73",
        "0xd0a": "Cortex-A75",
        "0xd0b": "Cortex-A76",
        "0xd0c": "Neoverse-N1",
        "0xd0d": "Cortex-A77",
        "0xd0e": "Cortex-A76AE",
        "0xd40": "Neoverse-V1",
        "0xd41": "Cortex-A78",
        "0xd42": "Cortex-A78AE",
        "0xd44": "Cortex-X1",
        "0xd46": "Cortex-A510",
        "0xd47": "Cortex-A710",
        "0xd48": "Cortex-X2",
        "0xd49": "Neoverse-N2",
        "0xd4a": "Neoverse-E1",
        "0xd4b": "Cortex-A78C",
        "0xd4d": "Cortex-A715",
        "0xd4e": "Cortex-X3",
        "0xd4f": "Neoverse-V2",
        "0xd80": "Cortex-A520",
        "0xd81": "Cortex-A720",
        "0xd82": "Cortex-X4",
        "0xd84": "Neoverse-V3",
        "0xd85": "Cortex-X925",
        "0xd87": "Cortex-A725",
        "0xd8e": "Neoverse-N3"
    ]
}

final class TaskHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var _task: Task<Void, Never>?
    private var _taskID: UUID?
    
    var task: Task<Void, Never>? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _task
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            _taskID = nil
            _task = newValue
        }
    }

    func set(id: UUID, task newTask: Task<Void, Never>) {
        lock.lock()
        let previous = _task
        _taskID = id
        _task = newTask
        lock.unlock()
        previous?.cancel()
    }

    func clear(ifMatching id: UUID) {
        lock.lock()
        if _taskID == id {
            _task = nil
            _taskID = nil
        }
        lock.unlock()
    }
    
    func cancel() {
        lock.lock()
        let t = _task
        _task = nil
        _taskID = nil
        lock.unlock()
        t?.cancel()
    }
    
    deinit {
        cancel()
    }
}
