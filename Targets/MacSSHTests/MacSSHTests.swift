import Testing
import Foundation
@testable import MacSSH

@Suite("MacSSH Security & Regression Tests", .serialized)
struct MacSSHTests {
    @Test("AppSettings persists syncEncryptData across restarts")
    func testSyncEncryptDataPersistence() {
        let key = "syncEncryptData"
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: key)
        defer {
            if let original {
                defaults.set(original, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        let settings = AppSettings()
        settings.syncEncryptData = true
        let reloaded = AppSettings()
        #expect(reloaded.syncEncryptData == true)

        reloaded.syncEncryptData = false
        let reloadedAgain = AppSettings()
        #expect(reloadedAgain.syncEncryptData == false)
    }

    @Test("EncryptionHelper v2 round-trip and wrong password rejection")
    func testEncryptionHelperV2() async throws {
        let plaintext = "[{\"name\":\"prod\",\"host\":\"10.0.0.1\"}]"
        let ciphertext = try await EncryptionHelper.encryptAsync(text: plaintext, password: "correct-horse-battery")
        #expect(ciphertext.hasPrefix("MACSSH_ENC:v2:"))

        let decrypted = try await EncryptionHelper.decryptAsync(encryptedText: ciphertext, password: "correct-horse-battery")
        #expect(decrypted == plaintext)

        var didThrow = false
        do {
            _ = try await EncryptionHelper.decryptAsync(encryptedText: ciphertext, password: "wrong-password")
        } catch {
            didThrow = true
        }
        #expect(didThrow)
    }

    @Test("GistSyncService rejects path traversal or malformed Gist IDs")
    func testGistIDValidation() {
        #expect(GistSyncService.isValidGistID("a1b2c3d4e5f6"))
        #expect(!GistSyncService.isValidGistID(""))
        #expect(!GistSyncService.isValidGistID("../users"))
        #expect(!GistSyncService.isValidGistID("abc/def"))
        #expect(!GistSyncService.isValidGistID("abc?foo=bar"))
    }

    @Test("ConnectionsStore.import returns nil on malformed JSON and writes 0600")
    func testConnectionsStoreMalformedImportAndPermissions() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("macssh-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let badURL = tmpDir.appendingPathComponent("corrupt.json")
        try Data("{not valid json".utf8).write(to: badURL)
        #expect(ConnectionsStore.import(from: badURL) == nil)

        let goodURL = tmpDir.appendingPathComponent("good.json")
        let conn = SSHConnection(name: "Test", host: "example.com", port: 2222, username: "alice")
        ConnectionsStore.export([conn], to: goodURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: goodURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
        let loaded = ConnectionsStore.import(from: goodURL)
        #expect(loaded?.count == 1)
        #expect(loaded?.first?.port == 2222)
    }

    @Test("URL validation blocks OpenSSH option injection in host and username")
    @MainActor
    func testURLHostAndUsernameValidation() {
        #expect(AppModel.isValidHost("192.168.1.10"))
        #expect(AppModel.isValidHost("prod.example.com"))
        #expect(AppModel.isValidHost("[::1]"))
        #expect(!AppModel.isValidHost("-oProxyCommand=id"))
        #expect(!AppModel.isValidHost("host name"))

        #expect(AppModel.isValidUsername("ubuntu"))
        #expect(AppModel.isValidUsername("alice.smith"))
        #expect(!AppModel.isValidUsername("-oProxyCommand=id"))
        #expect(!AppModel.isValidUsername("user name"))
        #expect(!AppModel.isValidUsername("user\nid"))

        let conn = SSHConnection(name: "Safe", host: "example.com", port: 2222, username: "alice")
        let cmd = GhosttyTerminalView.sshCommand(for: conn, keyPath: nil)
        #expect(cmd.contains("StrictHostKeyChecking=yes"))
        #expect(cmd.contains(" -l 'alice' -- 'example.com'"))
    }

    @Test("SFTPViewModel blocks path traversal on download and computes POSIX parent paths")
    @MainActor
    func testSFTPPathSafetyAndPOSIXParent() {
        let baseDir = URL(fileURLWithPath: "/tmp/macssh-sftp-downloads")
        #expect(SFTPViewModel.safeLocalDownloadURL(directory: baseDir, remoteName: "report.log") != nil)
        #expect(SFTPViewModel.safeLocalDownloadURL(directory: baseDir, remoteName: "../../../.zshrc") == nil)
        #expect(SFTPViewModel.safeLocalDownloadURL(directory: baseDir, remoteName: "..") == nil)
        #expect(SFTPViewModel.safeLocalDownloadURL(directory: baseDir, remoteName: "sub/file.txt") == nil)
        #expect(SFTPViewModel.safeLocalDownloadURL(directory: baseDir, remoteName: "a\\b") == nil)

        #expect(SFTPViewModel.parentPOSIXPath(of: "/var/log/nginx") == "/var/log")
        #expect(SFTPViewModel.parentPOSIXPath(of: "/var") == "/")
        #expect(SFTPViewModel.parentPOSIXPath(of: "/") == "/")
        #expect(SFTPViewModel.parentPOSIXPath(of: "./Documents") == ".")
    }

    @Test("SystemMetrics parser handles macOS, Linux, and comma-decimal locales")
    func testSystemMetricsParser() {
        let sample = """
        OS: Darwin (arm64)
        Uptime: 86400
        CPU_Model: Apple M3 Max
        CPU_Cores: 16
        Mem_Total: 33554432
        Mem_Free: 4194304
        Mem_Available: 16777216
        Buffers: 0
        Cached: 0
        Swap_Total: 0
        Swap_Free: 0
        Load: 1,50 2,25 3,00
        Processes: 412
        Disk: 500000000000 125000000000
        Net_Dev: 10000 20000
        CPU_Fallback: 320.0
        """
        var prevCpu: (idle: UInt64, total: UInt64)? = nil
        var prevNet: (rx: UInt64, tx: UInt64)? = (rx: 4000, tx: 8000)
        let m = TerminalSessionViewModel.parseMetricsOutput(sample, timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)

        #expect(m.uptimeSeconds == 86400)
        #expect(m.cpuCores == 16)
        #expect(m.load1Min == 1.50)
        #expect(m.load5Min == 2.25)
        #expect(m.load15Min == 3.00)
        #expect(m.memoryTotalBytes == 33554432 * 1024)
        #expect(m.memoryUsedBytes == 16777216 * 1024)
        #expect(m.diskTotalBytes == 500_000_000_000)
        #expect(m.diskUsedBytes == 125_000_000_000)
        #expect(abs(m.cpuUsage - 20.0) < 0.01)
        #expect(abs(m.networkRxSpeedBytes - 2000.0) < 0.01)
        #expect(abs(m.networkTxSpeedBytes - 4000.0) < 0.01)
    }

    @Test("ScreenRenderer survives clear + capture --last and clamps huge SU/SD loops")
    func testScreenRendererSafety() {
        let renderer = ScreenRenderer(columns: 80, rows: 24)
        // Generate > 24 lines with OSC 133 command markers, then clear scrollback (\x1b[3J)
        var data = Data()
        for i in 0..<40 {
            data.append(contentsOf: "line \(i)\r\n".utf8)
        }
        data.append(contentsOf: "\u{1B}]133;C\u{07}cmd output\r\n\u{1B}[3J\u{1B}]133;A\u{07}".utf8)
        renderer.feed(data)
        let rendered = renderer.render(includeScrollback: true, lastCommandOnly: true)
        #expect(rendered.count >= 0)

        // Huge CSI SU/SD count must clamp and finish instantaneously
        renderer.feed(Data("\u{1B}[999999999S\u{1B}[999999999Tdone".utf8))
        #expect(renderer.render().contains("done"))
    }

    @Test("WindowFrameStore restores valid frames, enforces minimums, clamps off-screen frames, and purges legacy keys")
    func testWindowFrameStoreInvariants() {
        let suiteName = "com.steveshi.macssh.tests.windowframe.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default size when unset
        let unsetSize = WindowFrameStore.initialDefaultSize(from: defaults)
        #expect(unsetSize.width == WindowFrameStore.defaultWindowWidth)
        #expect(unsetSize.height == WindowFrameStore.defaultWindowHeight)

        // Undersized frame falls back to default size
        defaults.set(NSStringFromRect(NSRect(x: 100, y: 100, width: 400, height: 300)), forKey: WindowFrameStore.frameKey)
        let smallSize = WindowFrameStore.initialDefaultSize(from: defaults)
        #expect(smallSize.width == WindowFrameStore.defaultWindowWidth)
        #expect(smallSize.height == WindowFrameStore.defaultWindowHeight)

        // Valid frame is preserved
        let validRect = NSRect(x: 120, y: 140, width: 1440, height: 900)
        defaults.set(NSStringFromRect(validRect), forKey: WindowFrameStore.frameKey)
        let restoredSize = WindowFrameStore.initialDefaultSize(from: defaults)
        #expect(restoredSize.width == 1440)
        #expect(restoredSize.height == 900)

        // Multi-screen & disconnected external display clamping
        let primary = (
            frame: NSRect(x: 0, y: 0, width: 1728, height: 1117),
            visibleFrame: NSRect(x: 0, y: 40, width: 1728, height: 1040)
        )
        let offscreen = NSRect(x: 3200, y: 200, width: 1200, height: 800)
        let clamped = WindowFrameStore.clampFrame(offscreen, toScreenFrames: [primary], fallbackVisibleFrame: primary.visibleFrame)
        #expect(clamped.origin.x >= primary.visibleFrame.minX)
        #expect(clamped.maxX <= primary.visibleFrame.maxX)
        #expect(clamped.width == 1200)
        #expect(clamped.height == 800)

        // Purge legacy ASLR SwiftUI keys while preserving stable key
        defaults.set("100 100 850 560 0 0 1728 1117 ", forKey: "NSWindow Frame SwiftUI.WindowGroup<unknown>-1")
        defaults.set("keep", forKey: "unrelatedKey")
        WindowFrameStore.purgeLegacySwiftUIWindowFrameKeys(in: defaults)
        #expect(defaults.object(forKey: "NSWindow Frame SwiftUI.WindowGroup<unknown>-1") == nil)
        #expect(defaults.string(forKey: WindowFrameStore.frameKey) == NSStringFromRect(validRect))
        #expect(defaults.string(forKey: "unrelatedKey") == "keep")
    }

    @Test("WindowFramePersistenceGate blocks launch writes and freezes on close or terminate")
    func testWindowFramePersistenceGateLifecycle() {
        var gate = WindowFramePersistenceGate()
        let saved = NSRect(x: 100, y: 100, width: 1400, height: 880)

        // Snapshot before observers: writes MUST be locked while restoring
        gate.beginRestoration(savedFrame: saved)
        #expect(gate.isRestoringFrame == true)
        #expect(gate.targetRestoredFrame == saved)
        #expect(gate.canPersist == false)

        // Completing restoration unlocks writes
        gate.completeInitialRestoration()
        #expect(gate.isRestoringFrame == false)
        #expect(gate.canPersist == true)

        // Programmatic frame application suppresses re-entrant persistence
        gate.isApplyingProgrammaticFrame = true
        #expect(gate.canPersist == false)
        gate.isApplyingProgrammaticFrame = false
        #expect(gate.canPersist == true)

        // Close/terminate allows one final persist then freezes permanently
        #expect(gate.freezeForCloseOrTerminate() == true)
        #expect(gate.canPersist == false)
        #expect(gate.freezeForCloseOrTerminate() == false)

        // User interaction unlocks restoration early
        var interactiveGate = WindowFramePersistenceGate()
        interactiveGate.beginRestoration(savedFrame: saved)
        interactiveGate.unlockForUserInteraction()
        #expect(interactiveGate.isRestoringFrame == false)
        #expect(interactiveGate.canPersist == true)
    }

    @Test("SSHConnection uses UUID as keychainAccount and caps history at 10 newest-first entries")
    func testSSHConnectionKeychainAndHistoryCap() {
        var conn = SSHConnection(name: "Prod", host: "10.0.0.1", port: 22, username: "ops")
        #expect(conn.keychainAccount == conn.id.uuidString)

        for i in 0..<15 {
            conn.appendHistory(isSuccess: i % 2 == 0, timestamp: Date(timeIntervalSince1970: Double(i)))
        }
        let history = conn.history ?? []
        #expect(history.count == SSHConnection.maxHistoryEntries)
        #expect(history.count == 10)
        #expect(history.first?.timestamp == Date(timeIntervalSince1970: 14))
        #expect(history.last?.timestamp == Date(timeIntervalSince1970: 5))
    }

    @Test("TerminalView mounts interactive PTY after host-key-verified auth failure and formats port without grouping")
    @MainActor
    func testTerminalPromptGatingAndPortFormatting() {
        let authErr = "SSH auth failed (-19)"

        // Must stay on prompt before host key verification or on non-auth/exited states
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .idle, lastErrorMessage: "", isTerminalActive: false, isProcessExited: false, isHostKeyVerified: false
        ) == true)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .connecting, lastErrorMessage: "", isTerminalActive: false, isProcessExited: false, isHostKeyVerified: false
        ) == true)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed("Connection refused"), lastErrorMessage: "Connection refused", isTerminalActive: false, isProcessExited: false, isHostKeyVerified: false
        ) == true)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed(authErr), lastErrorMessage: authErr, isTerminalActive: false, isProcessExited: true, isHostKeyVerified: true
        ) == true)

        // Must mount Ghostty PTY when host key passed verification even if libssh2 auth failed (-19)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed(authErr), lastErrorMessage: authErr, isTerminalActive: false, isProcessExited: false, isHostKeyVerified: true
        ) == false)
        // Must mount when connected or already active
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .connected, lastErrorMessage: "", isTerminalActive: false, isProcessExited: false, isHostKeyVerified: true
        ) == false)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed(authErr), lastErrorMessage: authErr, isTerminalActive: true, isProcessExited: false, isHostKeyVerified: false
        ) == false)

        // Port must never contain locale grouping separator (e.g. 28,222)
        let conn = SSHConnection(name: "Bandwagon", host: "104.224.158.187", port: 28222, username: "root")
        let endpoint = TerminalView.formattedEndpoint(for: conn)
        #expect(endpoint == "root@104.224.158.187:28222")
        #expect(!endpoint.contains(","))
    }

    @Test("TerminalView enables monitoring while visible regardless of inspector state and pauses on tab switch")
    @MainActor
    func testTerminalMonitoringVisibilityLifecycle() {
        let settings = AppSettings()
        let appModel = AppModel(settings: settings)
        let connA = SSHConnection(name: "ServerA", host: "10.0.0.1", port: 22, username: "ops")
        let connB = SSHConnection(name: "ServerB", host: "10.0.0.2", port: 22, username: "ops")
        let tabA = appModel.tabForConnection(connA)
        let tabB = appModel.tabForConnection(connB)

        // Default inspector tab is .sftp and inspector may be closed; status bar still needs monitoring.
        tabA.showInspector = false
        tabA.inspectorTab = .sftp
        #expect(tabA.terminalModel.isMonitoringVisible == false)

        TerminalView.activateTab(tabA)
        #expect(tabA.terminalModel.isMonitoringVisible == true)

        // Switching to another SSH tab looks up the previous tab and pauses its monitoring.
        #expect(appModel.sessionTab(withID: tabA.id) === tabA)
        if let oldTab = appModel.sessionTab(withID: tabA.id) {
            TerminalView.deactivateTab(oldTab)
        }
        TerminalView.activateTab(tabB)
        #expect(tabA.terminalModel.isMonitoringVisible == false)
        #expect(tabB.terminalModel.isMonitoringVisible == true)

        TerminalView.deactivateTab(tabB)
        #expect(tabB.terminalModel.isMonitoringVisible == false)
    }

    @Test("LocalTerminalStatusBar classifies running, clean exit, and error exit status dots")
    @MainActor
    func testLocalTerminalStatusDotClassification() {
        #expect(LocalTerminalStatusBar.statusDotKind(isProcessExited: false, exitCode: nil) == .running)
        #expect(LocalTerminalStatusBar.statusDotKind(isProcessExited: false, exitCode: 1) == .running)
        #expect(LocalTerminalStatusBar.statusDotKind(isProcessExited: true, exitCode: nil) == .exitedClean)
        #expect(LocalTerminalStatusBar.statusDotKind(isProcessExited: true, exitCode: 0) == .exitedClean)
        #expect(LocalTerminalStatusBar.statusDotKind(isProcessExited: true, exitCode: 1) == .exitedError)
        #expect(LocalTerminalStatusBar.statusDotKind(isProcessExited: true, exitCode: 130) == .exitedError)
    }

    @Test("LocalProcessMonitor detects dead PTY PID without falling back to sibling tabs")
    func testLocalProcessMonitorSnapshotLiveness() {
        let siblingProcs: [LocalProcessMonitor.ProcEntry] = [
            .init(pid: 200, ppid: 1, start: 100.0, name: "zsh"),
            .init(pid: 201, ppid: 200, start: 101.0, name: "vim")
        ]

        // Missing authoritative ptyPid must report exited, never grab sibling tab PID 200
        let deadSnapshot = LocalProcessMonitor.resolveProcessSnapshot(
            ptyPid: 999,
            foregroundPid: nil,
            hasObservedLiveProcess: true,
            procs: siblingProcs
        )
        #expect(deadSnapshot == LocalProcessSnapshot(processName: nil, isAlive: false))

        // Live ptyPid resolves newest descendant foreground process
        let liveSnapshot = LocalProcessMonitor.resolveProcessSnapshot(
            ptyPid: 200,
            foregroundPid: nil,
            hasObservedLiveProcess: false,
            procs: siblingProcs
        )
        #expect(liveSnapshot == LocalProcessSnapshot(processName: "vim", isAlive: true))

        // Daemon bridge wrapped by /usr/bin/login delegates foreground name to macsshd
        // without descending into a shared macsshd child belonging to another tab
        let daemonProcs: [LocalProcessMonitor.ProcEntry] = [
            .init(pid: 299, ppid: 1, start: 99.0, name: "login"),
            .init(pid: 300, ppid: 299, start: 100.0, name: "-macssh-cli"),
            .init(pid: 301, ppid: 300, start: 101.0, name: "macsshd"),
            .init(pid: 302, ppid: 301, start: 102.0, name: "other-tab-vim")
        ]
        let daemonSnapshot = LocalProcessMonitor.resolveProcessSnapshot(
            ptyPid: 299,
            foregroundPid: 299,
            hasObservedLiveProcess: true,
            procs: daemonProcs,
            daemonForegroundLookup: { "topgrade" }
        )
        #expect(daemonSnapshot == LocalProcessSnapshot(processName: "topgrade", isAlive: true))

        // Nil ptyPid after prior live observation reports exited when daemon session is gone
        let cleanedUpSnapshot = LocalProcessMonitor.resolveProcessSnapshot(
            ptyPid: nil,
            foregroundPid: nil,
            hasObservedLiveProcess: true,
            procs: siblingProcs,
            daemonForegroundLookup: { nil }
        )
        #expect(cleanedUpSnapshot == LocalProcessSnapshot(processName: nil, isAlive: false))
    }
}
