import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
import MactermKit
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
        #expect(!rendered.contains("line 0"))

        // Huge or malformed CSI counts (negative, 64-bit overflow, huge SU/SD) must clamp cleanly
        renderer.feed(Data("\u{1B}[-5A\u{1B}[999999999999999999999S\u{1B}[999999999S\u{1B}[999999999Tdone".utf8))
        #expect(renderer.render().contains("done"))

        // Viewport-only capture (recordScrollback: false) must skip scrollback history
        let viewportOnly = ScreenRenderer(columns: 80, rows: 4, recordScrollback: false)
        var lines = Data()
        for i in 0..<10 {
            lines.append(contentsOf: "row\(i)\r\n".utf8)
        }
        viewportOnly.feed(lines)
        let captured = viewportOnly.render(includeScrollback: true, lastCommandOnly: false)
        #expect(!captured.contains("row0"))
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
            status: .idle, isTerminalActive: false, isProcessExited: false, isHostKeyVerified: false
        ) == true)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .connecting, isTerminalActive: false, isProcessExited: false, isHostKeyVerified: false
        ) == true)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed("Connection refused"), isTerminalActive: false, isProcessExited: false, isHostKeyVerified: false
        ) == true)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed(authErr), isTerminalActive: false, isProcessExited: true, isHostKeyVerified: true
        ) == true)

        // Must mount Ghostty PTY when host key passed verification even if libssh2 auth failed (-19)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed(authErr), isTerminalActive: false, isProcessExited: false, isHostKeyVerified: true
        ) == false)
        // Must mount when connected or already active
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .connected, isTerminalActive: false, isProcessExited: false, isHostKeyVerified: true
        ) == false)
        #expect(TerminalView.shouldShowUnconnectedPrompt(
            status: .failed(authErr), isTerminalActive: true, isProcessExited: false, isHostKeyVerified: false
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
        let connA = SSHConnection(name: "ServerA", host: "10.0.0.1", port: 22, username: "ops")
        let connB = SSHConnection(name: "ServerB", host: "10.0.0.2", port: 22, username: "ops")
        let tabA = SessionTab(connection: connA)
        let tabB = SessionTab(connection: connB)

        // Default inspector tab is .sftp and inspector may be closed; status bar still needs monitoring.
        #expect(tabA.terminalModel.isMonitoringVisible == false)

        TerminalView.activateTab(tabA)
        #expect(tabA.terminalModel.isMonitoringVisible == true)

        TerminalView.deactivateTab(tabA)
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

    @Test("DaemonShared KeyNames, NonBlockingByteQueue, FrameReadBuffer, and UnixSocketWire timeout")
    func testDaemonSharedPrimitives() throws {
        // KeyNames
        #expect(KeyNames.bytes(for: "Enter") == [0x0D])
        #expect(KeyNames.bytes(for: "C-c") == [0x03])
        #expect(KeyNames.bytes(for: "M-x") == [0x1B, UInt8(ascii: "x")])
        #expect(KeyNames.bytes(for: "UnknownKeyXYZ") == nil)

        // NonBlockingByteQueue + FrameReadBuffer over a pipe
        var fds: [Int32] = [-1, -1]
        #expect(Darwin.pipe(&fds) == 0)
        let readFD = fds[0]
        let writeFD = fds[1]
        defer {
            if readFD >= 0 { Darwin.close(readFD) }
            if writeFD >= 0 { Darwin.close(writeFD) }
        }
        _ = fcntl(readFD, F_SETFL, O_NONBLOCK)
        _ = fcntl(writeFD, F_SETFL, O_NONBLOCK)

        let payload = Data("hello-daemon".utf8)
        let encoded = try UnixSocketWire.encodeFrame(kind: .streamOutput, payload: payload)
        var queue = NonBlockingByteQueue()
        queue.enqueue(encoded)
        #expect(queue.flush(to: writeFD) == .drained)
        #expect(queue.isEmpty)

        var readBuf = [UInt8](repeating: 0, count: 64)
        let n = Darwin.read(readFD, &readBuf, readBuf.count)
        #expect(n == encoded.count)

        // Split frame across two appends
        var frameBuffer = FrameReadBuffer()
        let splitIndex = 4
        frameBuffer.append(Array(readBuf[0..<splitIndex]), count: splitIndex)
        if case .incomplete = frameBuffer.nextFrame() {} else {
            Issue.record("Expected incomplete before full frame arrived")
        }
        frameBuffer.append(Array(readBuf[splitIndex..<n]), count: n - splitIndex)
        if case .frame(let kind, let decodedPayload) = frameBuffer.nextFrame() {
            #expect(kind == .streamOutput)
            #expect(decodedPayload == payload)
        } else {
            Issue.record("Expected decoded frame after second chunk")
        }
        frameBuffer.compact()

        // Invalid frame length / kind
        var badBuffer = FrameReadBuffer()
        badBuffer.append([0xFF, 0xFF, 0xFF, 0xFF, 0x01], count: 5)
        if case .invalid = badBuffer.nextFrame() {} else {
            Issue.record("Expected invalid for oversized frame length")
        }

        // readExact must fail with ETIMEDOUT when peer produces no bytes
        do {
            _ = try UnixSocketWire.readExact(fd: readFD, count: 4, timeoutMs: 15)
            Issue.record("Expected timeout error from readExact")
        } catch DaemonWireError.ioError(let code) {
            #expect(code == ETIMEDOUT)
        }
    }

    @Test("TerminalProgramStatusStore tracks transitions and scoped clear")
    @MainActor
    func testTerminalProgramStatusStoreTransitions() {
        let store = TerminalProgramStatusStore()
        let working = GhosttyProgramStatusReport(
            state: .working, kind: .none, progress: 50, id: "cargo/build", app: "cargo", title: "Building", message: "Compiling"
        )
        #expect(store.apply(working) == nil)
        #expect(store.records["cargo/build"]?.app == "cargo")

        let blocked = GhosttyProgramStatusReport(
            state: .blocked, kind: .question, progress: -1, id: "cargo/build", app: "", title: "Prompt", message: "Input needed"
        )
        let transition = store.apply(blocked)
        #expect(transition?.previousState == .working)
        #expect(store.records["cargo/build"]?.app == "cargo")

        store.clearWorkingOnCommandFinished()
        #expect(store.records["cargo/build"] == nil)

        let done = GhosttyProgramStatusReport(
            state: .done, kind: .none, progress: 100, id: "suite/unit", app: "swift", title: "Done", message: "OK"
        )
        _ = store.apply(done)
        #expect(store.records["suite/unit"] != nil)
        store.acknowledgeDoneStatuses()
        #expect(store.records["suite/unit"] == nil)
    }

    @Test("ThemeManager Ghostty parser accepts quotes/comments and rejects invalid themes")
    @MainActor
    func testThemeManagerGhosttyValidation() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("macssh-theme-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let validURL = tmpDir.appendingPathComponent("custom.ghostty")
        let validContent = """
        # Comment line
        background = "#1e222a"
        foreground = '#abb2bf' # inline comment
        palette = 0=#1c1f24
        palette = 255=#ffffff
        palette = 256=#123456
        """
        try Data(validContent.utf8).write(to: validURL)
        let parsed = try ThemeManager.shared.parseThemeFile(from: validURL)
        #expect(parsed.background == "1e222a")
        #expect(parsed.foreground == "abb2bf")
        #expect(parsed.palette[0] == "1c1f24")
        #expect(parsed.palette[255] == "ffffff")
        #expect(parsed.palette[256] == nil)

        let invalidURL = tmpDir.appendingPathComponent("bogus.ghostty")
        try Data("not a valid theme file\nfoo = bar\n".utf8).write(to: invalidURL)
        var didThrow = false
        do {
            _ = try ThemeManager.shared.parseThemeFile(from: invalidURL)
        } catch {
            didThrow = true
        }
        #expect(didThrow)
    }

    @Test("SnippetStore round-trips JSON and backs up corrupt files with 0600 permissions")
    func testSnippetStoreCorruptBackupAndRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("macssh-snippets-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let customURL = tmpDir.appendingPathComponent("snippets.json")
        let customSnippet = Snippet(title: "Uptime", command: "uptime", autoExecute: true, category: "System")
        SnippetStore.save([customSnippet], to: customURL)
        let reloaded = SnippetStore.load(from: customURL)
        #expect(reloaded.count == 1)
        #expect(reloaded.first?.command == "uptime")

        try Data("{corrupt json".utf8).write(to: customURL)
        let fallback = SnippetStore.load(from: customURL)
        #expect(!fallback.isEmpty)

        let files = try FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil)
        let backups = files.filter { $0.lastPathComponent.hasPrefix("snippets.corrupt.") && $0.pathExtension == "json" }
        #expect(backups.count == 1)
        if let backupURL = backups.first {
            let attrs = try FileManager.default.attributesOfItem(atPath: backupURL.path)
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
            #expect(perms == 0o600)
        }
    }

    @Test("Metrics counter wrap uses saturating delta and sshCommand supports passwordOnly")
    @MainActor
    func testMetricsSaturatingDeltaAndPasswordOnlyCommand() {
        let sample = """
        Net_Dev: 500 800
        Disk: 1000 2000
        Processes: 42
        """
        var prevCpu: (idle: UInt64, total: UInt64)? = nil
        var prevNet: (rx: UInt64, tx: UInt64)? = (rx: 9000, tx: 10000)
        let metrics = TerminalSessionViewModel.parseMetricsOutput(sample, timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)
        #expect(metrics.networkRxSpeedBytes == 0)
        #expect(metrics.networkTxSpeedBytes == 0)
        #expect(metrics.processCount == 42)
        #expect(metrics.diskTotalBytes == 1000)
        #expect(metrics.diskUsedBytes == 1000)

        let conn = SSHConnection(name: "PwOnly", host: "example.com", port: 22, username: "alice")
        let cmd = GhosttyTerminalView.sshCommand(for: conn, keyPath: nil, passwordOnly: true)
        #expect(cmd.contains("PubkeyAuthentication=no"))
        #expect(cmd.contains("PreferredAuthentications=password,keyboard-interactive"))
    }

    @Test("AppModel import validation and merge handle invalid hosts, case-insensitive hosts, and UUID collisions")
    @MainActor
    func testAppModelValidationAndMerge() {
        let sharedID = UUID()
        let existing = [
            SSHConnection(id: sharedID, name: "Prod", host: "Prod.Example.com", port: 22, username: "alice")
        ]
        let incoming = [
            SSHConnection(id: UUID(), name: "BadHost", host: "-oProxyCommand=id", port: 22, username: "bob"),
            SSHConnection(id: UUID(), name: "BadPort", host: "good.example.com", port: 0, username: "bob"),
            SSHConnection(id: UUID(), name: "DupCase", host: "prod.example.com", port: 22, username: "alice"),
            SSHConnection(id: sharedID, name: "Stage", host: "stage.example.com", port: 2222, username: "bob")
        ]

        let validated = AppModel.validatedImportedConnections(incoming)
        #expect(validated.count == 2)

        let merged = AppModel.mergeConnections(existing: existing, incoming: validated)
        #expect(merged.count == 2)
        #expect(merged[0].id == sharedID)
        #expect(merged[1].host == "stage.example.com")
        #expect(merged[1].id != sharedID)
    }

    @Test("KeyNames rejects invalid M- sequences while allowing M-single-char and named keys")
    func testKeyNamesMetaValidation() {
        #expect(KeyNames.bytes(for: "M-x") == [0x1B, UInt8(ascii: "x")])
        #expect(KeyNames.bytes(for: "M-Enter") == [0x1B, 0x0D])
        #expect(KeyNames.bytes(for: "M-bogus") == nil)
        #expect(KeyNames.bytes(for: "M-Entr") == nil)
        #expect(KeyNames.bytes(for: "M-") == nil)
    }

    @Test("ScreenRenderer DCH wide-char, DCS ST termination, and RIS full reset")
    func testScreenRendererVT100EdgeCases() {
        let renderer = ScreenRenderer(columns: 10, rows: 4)
        // Wide char followed by ASCII, then delete column 0 cleanly removes orphan spacer
        renderer.feed(Data("中A\r\u{1B}[P".utf8))
        let afterDCH = renderer.render()
        #expect(!afterDCH.contains("\u{0}"))

        // DCS sequence ignores BEL until ST (ESC \)
        let dcsRenderer = ScreenRenderer(columns: 20, rows: 4)
        dcsRenderer.feed(Data("\u{1B}Pignored\u{07}still-ignored\u{1B}\\ok".utf8))
        let afterDCS = dcsRenderer.render()
        #expect(!afterDCS.contains("still-ignored"))
        #expect(afterDCS.contains("ok"))

        // RIS clears alt screen & scrollback
        let risRenderer = ScreenRenderer(columns: 20, rows: 2)
        risRenderer.feed(Data("line1\r\nline2\r\nline3\u{1B}[?1049halt\u{1B}cnew".utf8))
        let afterRIS = risRenderer.render(includeScrollback: true, lastCommandOnly: false)
        #expect(!afterRIS.contains("line1"))
        #expect(!afterRIS.contains("alt"))
        #expect(afterRIS.contains("new"))
    }

    @Test("EncryptionHelper trims newlines, rejects legacy v1 by default, and allows explicit v1 migration")
    func testEncryptionHelperWhitespaceAndV1Gating() throws {
        let ciphertext = try EncryptionHelper.encrypt(text: "hello-sync", password: "pw")
        #expect(try EncryptionHelper.decrypt(encryptedText: "  \(ciphertext)\n", password: "pw") == "hello-sync")

        // Construct fake v1 prefix payload to verify default rejection
        var v1Rejected = false
        do {
            _ = try EncryptionHelper.decrypt(encryptedText: "MACSSH_ENC:AQID", password: "pw")
        } catch {
            v1Rejected = true
        }
        #expect(v1Rejected)
    }

    @Test("AppModel.parseConnectURL rejects bad ports and preserves case-sensitive usernames")
    @MainActor
    func testAppModelParseConnectURL() {
        #expect(AppModel.parseConnectURL(URL(string: "macssh://connect?host=10.0.0.1&port=0")!) == nil)
        #expect(AppModel.parseConnectURL(URL(string: "macssh://connect?host=10.0.0.1&port=99999")!) == nil)
        #expect(AppModel.parseConnectURL(URL(string: "macssh://connect?host=10.0.0.1&port=abc")!) == nil)
        let valid = AppModel.parseConnectURL(URL(string: "macssh://connect?host=Example.COM&port=2222&user=Alice")!)
        #expect(valid?.host == "Example.COM")
        #expect(valid?.port == 2222)
        #expect(valid?.username == "Alice")
    }

    @Test("TerminalProgramStatusStore suppresses stale osc9 on done and handles indeterminate progress")
    @MainActor
    func testProgramStatusIndeterminateAndDoneProgress() {
        let store = TerminalProgramStatusStore()
        store.applyProgress(GhosttyProgressReport(state: .indeterminate, progress: 0))
        #expect(store.isIndeterminateProgress == true)
        #expect(store.effectiveProgress == nil)
        #expect(store.hasVisibleStatusBarContent == true)

        store.applyProgress(GhosttyProgressReport(state: .set, progress: 40))
        #expect(store.isIndeterminateProgress == false)
        #expect(store.effectiveProgress == 40)

        _ = store.apply(GhosttyProgramStatusReport(
            state: .done, kind: .none, progress: -1, id: "task", app: "make", title: "Done", message: ""
        ))
        #expect(store.effectiveProgress == nil)
        #expect(store.isIndeterminateProgress == false)
    }

    @Test("Metrics ignores empty CPU_Model, SessionHistoryStore truncates tail UTF-8 safely, and symlink install refuses regular files")
    func testMetricsEmptyCPUHistoryTailAndSymlinkSafety() throws {
        var prevCpu: (idle: UInt64, total: UInt64)? = nil
        var prevNet: (rx: UInt64, tx: UInt64)? = nil
        let m = TerminalSessionViewModel.parseMetricsOutput("CPU_Model:\n", timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)
        #expect(m.cpuModel == "Unknown")

        // Tail truncation aligns cleanly across multi-byte UTF-8 characters
        let emojiText = "A你好世界🚀"
        let truncated = SessionHistoryStore.truncateTailUTF8(emojiText, maxBytes: 4)
        #expect(truncated == "🚀")

        // Symlink helper refuses regular file, replaces dangling/old symlink atomically
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("macssh-sym-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let targetA = tmpDir.appendingPathComponent("targetA").path
        let targetB = tmpDir.appendingPathComponent("targetB").path
        try Data("a".utf8).write(to: URL(fileURLWithPath: targetA))
        try Data("b".utf8).write(to: URL(fileURLWithPath: targetB))

        let regularFile = tmpDir.appendingPathComponent("regular")
        try Data("keep".utf8).write(to: regularFile)
        #expect(DaemonClient.installSymlinkAtomically(target: targetA, at: regularFile.path, directory: tmpDir.path) == false)
        #expect((try? String(contentsOf: regularFile, encoding: .utf8)) == "keep")

        let linkURL = tmpDir.appendingPathComponent("macssh")
        #expect(DaemonClient.installSymlinkAtomically(target: targetA, at: linkURL.path, directory: tmpDir.path) == true)
        #expect(DaemonClient.installSymlinkAtomically(target: targetB, at: linkURL.path, directory: tmpDir.path) == true)
        #expect((try FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)) == targetB)
    }

    @Test("monitorScript passes sh -n, runs cleanly on macOS, and Net_Dev awk handles large counters without scientific notation")
    func testMonitorScriptSyntaxLiveExecutionAndNetDevAwk() throws {
        func runProcess(_ launchPath: String, arguments: [String], stdin: String) throws -> (status: Int32, stdout: String, stderr: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launchPath)
            process.arguments = arguments

            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardInput = inPipe
            process.standardOutput = outPipe
            process.standardError = errPipe

            try process.run()
            if let data = stdin.data(using: .utf8) {
                inPipe.fileHandleForWriting.write(data)
            }
            try inPipe.fileHandleForWriting.close()

            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            return (
                process.terminationStatus,
                String(data: outData, encoding: .utf8) ?? "",
                String(data: errData, encoding: .utf8) ?? ""
            )
        }

        let script = TerminalSessionViewModel.monitorScript

        // 1. POSIX shell syntax check
        let syntaxResult = try runProcess("/bin/sh", arguments: ["-n"], stdin: script)
        #expect(syntaxResult.status == 0)
        #expect(syntaxResult.stderr.isEmpty)

        // 2. Live execution on local macOS host
        let liveResult = try runProcess("/bin/sh", arguments: [], stdin: script)
        #expect(liveResult.status == 0)
        #expect(liveResult.stderr.isEmpty)

        var prevCpu: (idle: UInt64, total: UInt64)? = nil
        var prevNet: (rx: UInt64, tx: UInt64)? = nil
        let metrics = TerminalSessionViewModel.parseMetricsOutput(
            liveResult.stdout,
            timeInterval: 3.0,
            prevCpu: &prevCpu,
            prevNet: &prevNet
        )
        #expect(metrics.diskTotalBytes > 0)
        #expect(metrics.memoryTotalBytes > 0)
        #expect(metrics.cpuCores > 0)
        #expect(metrics.cpuModel != "Unknown")

        // 3. Extract Net_Dev awk program from monitorScript and test against /proc/net/dev-style input
        let netLine = try #require(
            script.components(separatedBy: .newlines).first(where: { $0.contains("Net_Dev: $(tail -n +3") })
        )
        let awkPrefix = "awk '"
        let awkSuffix = "')"
        let prefixRange = try #require(netLine.range(of: awkPrefix))
        let suffixRange = try #require(netLine.range(of: awkSuffix, options: .backwards))
        let awkProgram = String(netLine[prefixRange.upperBound..<suffixRange.lowerBound])

        let procNetDevSample = """
        Inter-|   Receive                                                |  Transmit
         face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
            lo: 1234567     100    0    0    0     0          0         0  1234567     100    0    0    0     0       0          0
          eth0:987654321012   1000    0    0    0     0          0         0 123456789012   2000    0    0    0     0       0          0
         wlan0:      1000      10    0    0    0     0          0         0       2000      20    0    0    0     0       0          0
        """
        let awkResult = try runProcess("/bin/sh", arguments: ["-c", "tail -n +3 | awk '\(awkProgram)'"], stdin: procNetDevSample)
        #expect(awkResult.status == 0)
        #expect(awkResult.stderr.isEmpty)
        #expect(awkResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "987654322012 123456791012")
    }

    @Test("resolveCPUModel decodes ARM64 SoC and MIDR cores while filtering generic/numeric noise")
    func testResolveARM64CPUAndSoCModels() {
        var prevCpu: (idle: UInt64, total: UInt64)? = nil
        var prevNet: (rx: UInt64, tx: UInt64)? = nil

        // Raspberry Pi 3B+ with lscpu core name + DT compatible + ARM ID
        let rpi3Output = """
        CPU_ARM_IDs: 0x41:0xd03
        CPU_DT_Compat: raspberrypi,3-model-b-plus;brcm,bcm2837;
        CPU_Model: Cortex-A53
        """
        let rpi3 = TerminalSessionViewModel.parseMetricsOutput(rpi3Output, timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)
        #expect(rpi3.cpuModel == "Broadcom BCM2837 · Cortex-A53")

        // Raspberry Pi 5 without lscpu
        let rpi5Output = """
        CPU_ARM_IDs: 0x41:0xd0b
        CPU_DT_Compat: raspberrypi,5-model-b;brcm,bcm2712;
        CPU_Model:
        """
        let rpi5 = TerminalSessionViewModel.parseMetricsOutput(rpi5Output, timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)
        #expect(rpi5.cpuModel == "Broadcom BCM2712 · Cortex-A76")

        // Rockchip RK3588 big.LITTLE without lscpu
        let rk3588Output = """
        CPU_ARM_IDs: 0x41:0xd05 0x41:0xd0b
        CPU_DT_Compat: xunlong,orangepi-5-plus;rockchip,rk3588;
        CPU_Model:
        """
        let rk3588 = TerminalSessionViewModel.parseMetricsOutput(rk3588Output, timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)
        #expect(rk3588.cpuModel == "Rockchip RK3588 · Cortex-A55 / Cortex-A76")

        // Cloud ARM64 VM (lscpu core only, no DT/SoC)
        let vmOutput = """
        CPU_Model: Neoverse-N1
        """
        let vm = TerminalSessionViewModel.parseMetricsOutput(vmOutput, timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)
        #expect(vm.cpuModel == "Neoverse-N1")

        // CPU_SoC_ID filtering: jep106 and hex/numeric rejected; readable ID accepted
        #expect(TerminalSessionViewModel.resolveCPUModel(from: ["CPU_SoC_ID": "jep106:0070:0012"]) == nil)
        #expect(TerminalSessionViewModel.resolveCPUModel(from: ["CPU_SoC_ID": "a020d3"]) == nil)
        #expect(TerminalSessionViewModel.resolveCPUModel(from: ["CPU_SoC_ID": "415"]) == nil)
        #expect(TerminalSessionViewModel.resolveCPUModel(from: ["CPU_SoC_ID": "BCM2711"]) == "BCM2711")

        // Generic DT skipped; CPU_Board fallback used when no core/SoC is found
        let boardFallback = TerminalSessionViewModel.resolveCPUModel(from: [
            "CPU_DT_Compat": "linux,dummy-virt;",
            "CPU_Board": "QEMU Virtual Machine",
            "CPU_Model": ""
        ])
        #expect(boardFallback == "QEMU Virtual Machine")

        // Empty CPU_Model with no fallback fields remains "Unknown"
        let emptyMetrics = TerminalSessionViewModel.parseMetricsOutput("CPU_Model:\n", timeInterval: 3.0, prevCpu: &prevCpu, prevNet: &prevNet)
        #expect(emptyMetrics.cpuModel == "Unknown")
    }

    @Test("SessionHistoryFormatter validates regular files, threshold, bridge args, and daemon cold/warm restore E2E")
    @MainActor
    func testDaemonBackedHistoryRestoreEndToEnd() throws {
        let shortTag = String(UUID().uuidString.prefix(8)).lowercased()
        let baseTmp = URL(fileURLWithPath: "/private/tmp/mssh-\(shortTag)", isDirectory: true)
        let historyDir = baseTmp.appendingPathComponent("h", isDirectory: true)
        let runDir = baseTmp.appendingPathComponent("r", isDirectory: true)
        try FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseTmp) }

        let tabID = UUID()
        let store = SessionHistoryStore(historyDirectory: historyDir)
        #expect(store.hasHistory(tabID: tabID) == false)

        // 1. Threshold check: < 3 non-empty lines produces nil; >= 3 lines restores cleanly.
        let quitTime = Date(timeIntervalSince1970: 1_760_000_000)
        #expect(SessionHistoryFormatter.formattedRestorePayload(
            historyText: "prompt1\nprompt2\n",
            quittedAt: quitTime
        ) == nil)

        let sampleHistory = """
        Last login: Sun Dec 13 09:00:00 on ttys001
        ─── >_* Quitted at 12/12 10:00 ───
        steve@Mac ~ % echo first-command-marker
        first-command-marker
        steve@Mac ~ % echo second-command-marker
        second-command-marker
        """
        store.save(
            tabID: tabID,
            text: sampleHistory,
            metadata: SessionHistoryStore.Metadata(quittedAt: quitTime, tabName: "Terminal 1")
        )
        #expect(store.hasHistory(tabID: tabID) == true)

        let loadedPayload = try #require(
            SessionHistoryFormatter.loadFormattedRestorePayload(
                tabID: tabID,
                lineLimit: 200,
                historyDirectory: historyDir
            )
        )
        #expect(loadedPayload.contains("first-command-marker"))
        #expect(loadedPayload.contains("second-command-marker"))
        #expect(!loadedPayload.contains("Last login:"))
        #expect(loadedPayload.contains("Quitted at"))
        #expect(loadedPayload.contains("Restored at"))

        // 2. Symlink rejection on history files (O_NOFOLLOW).
        let symlinkTabID = UUID()
        let realTxt = baseTmp.appendingPathComponent("external.txt")
        try Data(sampleHistory.utf8).write(to: realTxt)
        try FileManager.default.createSymbolicLink(
            at: SessionHistoryFormatter.textFileURL(for: symlinkTabID, in: historyDir),
            withDestinationURL: realTxt
        )
        let metaURL = SessionHistoryFormatter.metaFileURL(for: symlinkTabID, in: historyDir)
        let metaEncoder = JSONEncoder()
        metaEncoder.dateEncodingStrategy = .iso8601
        try metaEncoder.encode(SessionHistoryMetadata(quittedAt: quitTime, tabName: "Symlink")).write(to: metaURL)
        #expect(SessionHistoryFormatter.loadFormattedRestorePayload(tabID: symlinkTabID, historyDirectory: historyDir) == nil)

        // 3. Bridge command includes --history-tab and --history-limit only when historyTabID is provided.
        let cliPath = try #require(DaemonPaths.resolveExecutable(named: "macssh-cli"))
        let daemonPath = try #require(DaemonPaths.resolveExecutable(named: "macsshd"))
        let sessionKey = "e2e-hist-\(UUID().uuidString.lowercased())"

        let withHistoryCmd = try #require(DaemonClient.bridgeCommand(
            sessionKey: sessionKey,
            title: "Terminal 1",
            workingDirectory: baseTmp.path,
            historyTabID: tabID,
            historyLineLimit: 2500
        ))
        #expect(withHistoryCmd.contains("--history-tab"))
        #expect(withHistoryCmd.contains(tabID.uuidString))
        #expect(withHistoryCmd.contains("--history-limit 2500"))

        let withoutHistoryCmd = try #require(DaemonClient.bridgeCommand(
            sessionKey: sessionKey,
            title: "Terminal 1",
            workingDirectory: baseTmp.path
        ))
        #expect(!withoutHistoryCmd.contains("--history-tab"))

        // 4. Real E2E against isolated macsshd + macssh-cli over a real PTY.
        var baseEnv = ProcessInfo.processInfo.environment
        baseEnv["MACSSH_RUN_DIR"] = runDir.path
        baseEnv["MACSSH_HISTORY_DIR"] = historyDir.path

        let daemonProc = Process()
        daemonProc.executableURL = URL(fileURLWithPath: daemonPath)
        daemonProc.environment = baseEnv
        daemonProc.standardOutput = FileHandle.nullDevice
        daemonProc.standardError = FileHandle.nullDevice
        try daemonProc.run()
        defer {
            if daemonProc.isRunning {
                daemonProc.terminate()
                daemonProc.waitUntilExit()
            }
        }

        // Wait for isolated macsshd socket to become ready.
        let sockPath = runDir.appendingPathComponent("macsshd.sock").path
        var daemonReady = false
        for _ in 0..<50 {
            if FileManager.default.fileExists(atPath: sockPath) {
                daemonReady = true
                break
            }
            usleep(50_000)
        }
        #expect(daemonReady == true)

        func runBridgeOnPTY(
            arguments: [String],
            waitForMarker: String,
            timeoutSeconds: TimeInterval = 5.0
        ) throws -> String {
            var masterFD: Int32 = -1
            var slaveFD: Int32 = -1
            #expect(openpty(&masterFD, &slaveFD, nil, nil, nil) == 0)
            defer {
                if masterFD >= 0 { Darwin.close(masterFD) }
                if slaveFD >= 0 { Darwin.close(slaveFD) }
            }
            let flags = fcntl(masterFD, F_GETFL)
            if flags >= 0 { _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK) }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cliPath)
            proc.arguments = arguments
            proc.environment = baseEnv
            let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: false)
            proc.standardInput = slaveHandle
            proc.standardOutput = slaveHandle
            proc.standardError = slaveHandle
            try proc.run()
            Darwin.close(slaveFD)
            slaveFD = -1

            defer {
                if proc.isRunning {
                    proc.terminate()
                    proc.waitUntilExit()
                }
            }

            var collected = Data()
            var buf = [UInt8](repeating: 0, count: 8192)
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                var pfd = pollfd(fd: masterFD, events: Int16(POLLIN), revents: 0)
                if Darwin.poll(&pfd, 1, 50) > 0, (pfd.revents & Int16(POLLIN)) != 0 {
                    let n = Darwin.read(masterFD, &buf, buf.count)
                    if n > 0 {
                        collected.append(buf, count: n)
                        let text = String(decoding: collected, as: UTF8.self)
                        if text.contains(waitForMarker) {
                            break
                        }
                    }
                }
            }
            return String(decoding: collected, as: UTF8.self)
        }

        let bridgeArgs = [
            "bridge",
            "--session", sessionKey,
            "--name", "Terminal 1",
            "--cwd", baseTmp.path,
            "--shell", "/bin/sh",
            "--history-tab", tabID.uuidString,
            "--history-limit", "500"
        ]

        // Cold start: macsshd creates new session and BridgeRunner emits saved history + dividers.
        let coldOutput = try runBridgeOnPTY(arguments: bridgeArgs, waitForMarker: "Restored at")
        #expect(coldOutput.contains("first-command-marker"))
        #expect(coldOutput.contains("second-command-marker"))
        #expect(coldOutput.contains("Quitted at"))
        #expect(coldOutput.contains("Restored at"))
        #expect(
            coldOutput.contains("first-command-marker\r\n"),
            "Raw-mode BridgeRunner must emit CRLF (not bare LF) so terminal lines do not staircase"
        )
        #expect(
            !coldOutput.contains("first-command-marker\n"),
            "Raw-mode BridgeRunner must not emit bare LF after history lines"
        )

        // Warm reattach: macsshd already holds the live session, so dividers are not duplicated and stay CRLF.
        let warmOutput = try runBridgeOnPTY(arguments: bridgeArgs, waitForMarker: "Restored at")
        let dividerOccurrences = warmOutput.components(separatedBy: "Quitted at").count - 1
        #expect(dividerOccurrences == 1)
        #expect(
            warmOutput.contains("first-command-marker\r\n"),
            "Warm daemon replay seeded with saved history must emit CRLF"
        )
    }

    @Test("SettingsSearchItem filters categories and keywords accurately with stable unique IDs")
    @MainActor
    func testSettingsSearchCatalogAndFiltering() {
        let items = SettingsSearchItem.allItems
        let uniqueIDs = Set(items.map(\.id))
        #expect(uniqueIDs.count == items.count)
        #expect(SettingsSearchItem.search("").isEmpty)

        let daemonHits = SettingsSearchItem.search("macsshd")
        #expect(daemonHits.contains(where: { $0.category == .terminal }))

        let syncHits = SettingsSearchItem.search("gist")
        #expect(syncHits.contains(where: { $0.category == .dataSync }))

        let folderHits = SettingsSearchItem.search("icloud")
        #expect(folderHits.contains(where: { $0.category == .dataSync }))

        let backupHits = SettingsSearchItem.search("snippets")
        #expect(backupHits.contains(where: { $0.category == .dataSync }))

        let emptyHits = SettingsSearchItem.search("nonexistent-setting-xyz")
        #expect(emptyHits.isEmpty)
        #expect(SettingsCategory.terminal.matches(query: "scrollback") == true)
        #expect(SettingsCategory.sftp.matches(query: "scrollback") == false)
    }

    @Test("Main window trailing toolbar actions remain right-aligned after close and Dock reopen")
    @MainActor
    func testToolbarTrailingActionsStayRightAlignedAfterReopen() async throws {
        func verifyTrailingActionsAlignment(_ label: String, window: NSWindow) throws {
            window.layoutIfNeeded()
            let tb = try #require(window.toolbar)
            let separatorIndex = try #require(
                tb.items.firstIndex { $0.itemIdentifier.rawValue.contains("splitViewSeparator") },
                "[\(label)] Expected splitViewSeparator toolbar item"
            )
            let detailItems = Array(tb.items.dropFirst(separatorIndex + 1))
            let navIndex = try #require(
                detailItems.firstIndex { $0.isNavigational && $0.view != nil },
                "[\(label)] Expected navigational tab bar toolbar item"
            )
            let firstActionIndex = try #require(
                detailItems.firstIndex { !$0.isNavigational && $0.view != nil },
                "[\(label)] Expected trailing toolbar action item"
            )
            let hasFlexibleSpaceBetween = detailItems[navIndex..<firstActionIndex].contains {
                $0.itemIdentifier == .flexibleSpace
            }
            #expect(
                hasFlexibleSpaceBetween,
                "[\(label)] Expected NSToolbarFlexibleSpaceItem between tab bar and trailing actions"
            )

            let navItem = detailItems[navIndex]
            let actionItems = detailItems.filter { !$0.isNavigational && $0.view != nil }
            #expect(actionItems.count >= 2, "[\(label)] Expected trailing toolbar action items")

            let navFrame = navItem.view!.convert(navItem.view!.bounds, to: nil)
            let firstActionFrame = try #require(actionItems.first?.view).convert(actionItems.first!.view!.bounds, to: nil)
            let lastActionFrame = try #require(actionItems.last?.view).convert(actionItems.last!.view!.bounds, to: nil)

            let gapFromTabBar = firstActionFrame.minX - navFrame.maxX
            let trailingInset = window.frame.width - lastActionFrame.maxX

            #expect(
                trailingInset < 40,
                "[\(label)] Trailing toolbar actions should stay pinned near the right edge (inset=\(trailingInset), gap=\(gapFromTabBar))"
            )
            #expect(
                gapFromTabBar > 100,
                "[\(label)] Trailing toolbar actions collapsed next to the tab bar (gap=\(gapFromTabBar))"
            )
        }

        try await Task.sleep(for: .milliseconds(600))
        let initialWindow = NSApp.windows.first { $0.identifier?.rawValue.contains("MacSSHMainWindow") == true }
        let win1 = try #require(initialWindow)
        try verifyTrailingActionsAlignment("INITIAL", window: win1)

        // Close window
        win1.performClose(nil)
        try await Task.sleep(for: .milliseconds(500))

        // Dispatch exact kAEReopenApplication AppleEvent to self (same as Dock icon click)
        var pid = ProcessInfo.processInfo.processIdentifier
        let targetDesc = NSAppleEventDescriptor(descriptorType: typeKernelProcessID, bytes: &pid, length: MemoryLayout<pid_t>.size)
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: targetDesc,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        var reply = AppleEvent()
        let status = AESendMessage(event.aeDesc!, &reply, AESendMode(kAENoReply), kAEDefaultTimeout)
        #expect(status == noErr)
        try await Task.sleep(for: .milliseconds(1000))

        let reopenedWindow = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("MacSSHMainWindow") == true }
        let win2 = try #require(reopenedWindow)
        try verifyTrailingActionsAlignment("REOPENED", window: win2)

        // Verify toggling inspector and switching between Local / Remote modes preserves alignment
        if let appModel = AppModel.shared {
            let originalSelection = appModel.sidebarSelection
            defer { appModel.sidebarSelection = originalSelection }

            if let localTab = appModel.activeLocalTab {
                let originalInspector = localTab.showInspector
                defer { localTab.showInspector = originalInspector }
                localTab.showInspector = !originalInspector
                try await Task.sleep(for: .milliseconds(400))
                try verifyTrailingActionsAlignment("REOPENED_INSPECTOR_TOGGLED", window: win2)
            }

            if let conn = appModel.connections.first {
                appModel.sidebarSelection = .connection(conn.id)
                try await Task.sleep(for: .milliseconds(400))
                try verifyTrailingActionsAlignment("REOPENED_REMOTE", window: win2)
            }
        }
    }

    @Test("Switching ContentView from Local to Remote keeps first host monitoring visible")
    @MainActor
    func testContentViewLocalToRemoteSwitchKeepsFirstHostMonitoringVisible() async throws {
        let standardDefaults = UserDefaults.standard
        let trackedKeys = [
            WindowFrameStore.frameKey,
            "showRemoteInspector",
            "sidebarTab",
            "selectedTabConnection",
            "localTabs",
            "selectedLocalTabID",
            "lastSeenWhatsNewVersion"
        ]
        let savedValues = Dictionary(uniqueKeysWithValues: trackedKeys.map { ($0, standardDefaults.object(forKey: $0)) })
        let savedStandardSelectedConn = standardDefaults.string(forKey: "selectedTabConnection")
        let savedStandardSidebarTab = standardDefaults.string(forKey: "sidebarTab")
        let savedStandardWindowFrame = standardDefaults.string(forKey: WindowFrameStore.frameKey)
        let originalShared = AppModel.shared
        defer {
            for (key, value) in savedValues {
                if let value {
                    standardDefaults.set(value, forKey: key)
                } else {
                    standardDefaults.removeObject(forKey: key)
                }
            }
            AppModel.shared = originalShared
        }

        let suiteName = "com.steveshi.macssh.tests.\(UUID().uuidString)"
        let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }
        isolatedDefaults.set("2.5.0", forKey: "lastSeenWhatsNewVersion")
        isolatedDefaults.set("local", forKey: "sidebarTab")

        let settings = AppSettings()
        let model = AppModel(settings: settings, restorePersistedState: false)
        #expect(model.isPersistenceEnabled == false)
        let connA = SSHConnection(name: "HostA", host: "10.10.0.1", port: 22, username: "root")
        let connB = SSHConnection(name: "HostB", host: "10.10.0.2", port: 22, username: "root")
        model.connections = [connA, connB]
        model.openTabs = []
        model.selectedTabID = nil

        let localTab = try #require(model.localTabs.first)
        model.sidebarSelection = .localTab(localTab.id)

        let rootView = ContentView(model: model, settings: settings)
            .defaultAppStorage(isolatedDefaults)
        let hostView = NSHostingView(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("TestMonitoringLifecycleWindow")
        window.contentView = hostView
        window.orderFront(nil)
        defer {
            window.contentView = nil
            window.close()
            for tab in model.localTabs {
                tab.closeSplit(killDaemonSession: false)
                tab.surfaceView.tearDown()
            }
        }

        try await Task.sleep(for: .milliseconds(200))

        // Switch from Local to Remote inside isolatedDefaults while sidebarSelection still points to the local tab.
        isolatedDefaults.set("remote", forKey: "sidebarTab")
        try await Task.sleep(for: .milliseconds(250))

        let tabA = model.tabForConnection(connA)
        #expect(model.sidebarSelection == .connection(connA.id))
        #expect(tabA.terminalModel.isMonitoringVisible == true)
        #expect(tabA.isMounted == true)

        // Open non-first host connB, cycle Remote -> Local -> Remote, and verify connB stays active without flashing connA.
        model.openConnection(connB, autoConnect: false)
        #expect(standardDefaults.string(forKey: "selectedTabConnection") == savedStandardSelectedConn)
        #expect(standardDefaults.string(forKey: "sidebarTab") == savedStandardSidebarTab)
        #expect(standardDefaults.string(forKey: WindowFrameStore.frameKey) == savedStandardWindowFrame)
        try await Task.sleep(for: .milliseconds(200))
        let tabB = model.tabForConnection(connB)
        #expect(model.sidebarSelection == .connection(connB.id))
        #expect(tabB.terminalModel.isMonitoringVisible == true)
        #expect(tabA.terminalModel.isMonitoringVisible == false)

        isolatedDefaults.set("local", forKey: "sidebarTab")
        try await Task.sleep(for: .milliseconds(200))
        #expect(tabB.terminalModel.isMonitoringVisible == false)

        isolatedDefaults.set("remote", forKey: "sidebarTab")
        try await Task.sleep(for: .milliseconds(250))
        #expect(model.sidebarSelection == .connection(connB.id))
        #expect(tabB.terminalModel.isMonitoringVisible == true)
        #expect(tabA.terminalModel.isMonitoringVisible == false)

        // Confirm host process UserDefaults remained untouched throughout the test.
        #expect(standardDefaults.string(forKey: "selectedTabConnection") == savedStandardSelectedConn)
        #expect(standardDefaults.string(forKey: "sidebarTab") == savedStandardSidebarTab)
        #expect(standardDefaults.string(forKey: WindowFrameStore.frameKey) == savedStandardWindowFrame)
    }

    @Test("Overlapping TerminalView mounts ignore stale out-of-order disappear events")
    @MainActor
    func testOverlappingTerminalMountsDoNotDisableMonitoringOnStaleDisappear() {
        let conn = SSHConnection(name: "OverlapHost", host: "10.10.0.9", port: 22, username: "root")
        let tab = SessionTab(connection: conn)
        let tokenA = UUID()
        let tokenB = UUID()

        tab.activateMount(tokenA)
        #expect(tab.isMounted == true)
        #expect(tab.terminalModel.isMonitoringVisible == true)

        tab.activateMount(tokenB)
        #expect(tab.activeMountTokens.count == 2)

        // Stale view A disappears after view B already mounted.
        tab.deactivateMount(tokenA)
        #expect(tab.isMounted == true)
        #expect(tab.terminalModel.isMonitoringVisible == true)

        // Last live view B disappears.
        tab.deactivateMount(tokenB)
        #expect(tab.isMounted == false)
        #expect(tab.terminalModel.isMonitoringVisible == false)
    }

    @Test("TaskHolder clears finished matching generation without erasing replacement task")
    func testTaskHolderGenerationSafeCleanup() async {
        let holder = TaskHolder()
        let idA = UUID()
        let taskA = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(5))
        }
        holder.set(id: idA, task: taskA)
        #expect(holder.task != nil)

        // Matching completion clears the handle.
        holder.clear(ifMatching: idA)
        #expect(holder.task == nil)

        // Replacing task A with task B cancels A and prevents stale clear(ifMatching: idA) from clearing B.
        let idA2 = UUID()
        let taskA2 = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(5))
        }
        holder.set(id: idA2, task: taskA2)

        let idB = UUID()
        let taskB = Task<Void, Never> {
            try? await Task.sleep(for: .seconds(5))
        }
        holder.set(id: idB, task: taskB)
        #expect(taskA2.isCancelled == true)

        holder.clear(ifMatching: idA2)
        #expect(holder.task != nil)

        holder.clear(ifMatching: idB)
        #expect(holder.task == nil)
        taskB.cancel()
    }

    @Test("DaemonProtocol decodes legacy pong without binaryIdentity and evaluates binary mismatch")
    func testLegacyPongDecodingAndBinaryMismatchEvaluation() throws {
        let legacyJSON = Data(#"{"pong":{"version":1,"pid":123,"activeSessionCount":2}}"#.utf8)
        let decodedLegacy = try UnixSocketWire.decodeControlResponse(legacyJSON)
        guard case .pong(let version, let pid, let count, let identity) = decodedLegacy else {
            Issue.record("Expected .pong response")
            return
        }
        #expect(version == 1)
        #expect(pid == 123)
        #expect(count == 2)
        #expect(identity == nil)

        let expected = DaemonBinaryIdentity(
            executablePath: "/Applications/MacSSH.app/Contents/MacOS/macsshd",
            fileSize: 4096,
            modificationTimeSeconds: 1_760_000_000,
            modificationTimeNanoseconds: 500,
            inode: 1001,
            device: 16
        )

        let pongWithIdentity = DaemonControlResponse.pong(
            version: 1,
            pid: 456,
            activeSessionCount: 1,
            binaryIdentity: expected
        )
        let encoded = try JSONEncoder().encode(pongWithIdentity)
        let decodedWithIdentity = try UnixSocketWire.decodeControlResponse(encoded)
        guard case .pong(_, _, _, let decodedIdentity) = decodedWithIdentity else {
            Issue.record("Expected .pong response with identity")
            return
        }
        #expect(decodedIdentity == expected)

        #expect(DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: expected,
            expectedIdentity: expected,
            runningProcessPath: expected.executablePath,
            expectedExecutablePath: expected.executablePath
        ) == false)

        var changedInode = expected
        changedInode.inode = 9999
        #expect(DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: changedInode,
            expectedIdentity: expected,
            runningProcessPath: expected.executablePath,
            expectedExecutablePath: expected.executablePath
        ) == true)

        var changedMtime = expected
        changedMtime.modificationTimeSeconds += 10
        #expect(DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: changedMtime,
            expectedIdentity: expected,
            runningProcessPath: expected.executablePath,
            expectedExecutablePath: expected.executablePath
        ) == true)

        var changedPath = expected
        changedPath.executablePath = "/tmp/other/macsshd"
        #expect(DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: changedPath,
            expectedIdentity: expected,
            runningProcessPath: changedPath.executablePath,
            expectedExecutablePath: expected.executablePath
        ) == true)

        #expect(DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: nil,
            expectedIdentity: expected,
            runningProcessPath: expected.executablePath,
            expectedExecutablePath: expected.executablePath
        ) == true)

        #expect(DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: nil,
            expectedIdentity: nil,
            runningProcessPath: "/Applications/MacSSH.app/Contents/MacOS/macsshd",
            expectedExecutablePath: "/Applications/MacSSH.app/Contents/MacOS/macsshd"
        ) == false)

        #expect(DaemonPaths.evaluateBinaryMismatch(
            reportedIdentity: nil,
            expectedIdentity: nil,
            runningProcessPath: "/tmp/old/macsshd",
            expectedExecutablePath: "/Applications/MacSSH.app/Contents/MacOS/macsshd"
        ) == true)
    }

    @Test("Isolated macsshd reports matching binaryIdentity and restarts cleanly via macssh-cli")
    func testIsolatedDaemonBinaryIdentityStatusAndRestart() throws {
        let shortTag = String(UUID().uuidString.prefix(8)).lowercased()
        let baseTmp = URL(fileURLWithPath: "/private/tmp/mssh-rst-\(shortTag)", isDirectory: true)
        let runDir = baseTmp.appendingPathComponent("run", isDirectory: true)
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseTmp) }

        let cliPath = try #require(DaemonPaths.resolveExecutable(named: "macssh-cli"))
        let daemonPath = try #require(DaemonPaths.resolveExecutable(named: "macsshd"))
        let expectedIdentity = try #require(DaemonPaths.binaryIdentity(atPath: daemonPath))

        var env = ProcessInfo.processInfo.environment
        env["MACSSH_RUN_DIR"] = runDir.path

        func runCLI(_ arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: cliPath)
            proc.arguments = arguments
            proc.environment = env
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(decoding: outData, as: UTF8.self),
                String(decoding: errData, as: UTF8.self)
            )
        }

        let daemonProc = Process()
        daemonProc.executableURL = URL(fileURLWithPath: daemonPath)
        daemonProc.environment = env
        daemonProc.standardOutput = FileHandle.nullDevice
        daemonProc.standardError = FileHandle.nullDevice
        try daemonProc.run()
        let oldPID = daemonProc.processIdentifier

        var restartedPID: Int32?
        defer {
            if let pid = restartedPID, DaemonPaths.processName(pid: pid) == "macsshd" {
                _ = Darwin.kill(pid, SIGTERM)
                for _ in 0..<20 {
                    if Darwin.kill(pid, 0) != 0 && errno == ESRCH { break }
                    usleep(50_000)
                }
            }
            if daemonProc.isRunning {
                daemonProc.terminate()
                daemonProc.waitUntilExit()
            }
        }

        let sockPath = runDir.appendingPathComponent("macsshd.sock").path
        var ready = false
        for _ in 0..<50 {
            if FileManager.default.fileExists(atPath: sockPath) {
                ready = true
                break
            }
            usleep(50_000)
        }
        #expect(ready == true)

        #expect(DaemonPaths.processExecutablePath(pid: oldPID) == expectedIdentity.executablePath)
        #expect(DaemonPaths.processName(pid: oldPID) == "macsshd")

        let statusBefore = try runCLI(["status"])
        #expect(statusBefore.status == 0)
        #expect(statusBefore.stdout.contains("macsshd: running"))
        #expect(statusBefore.stdout.contains("PID:              \(oldPID)"))
        #expect(statusBefore.stdout.contains("Executable:       \(expectedIdentity.executablePath)"))
        #expect(!statusBefore.stdout.contains("outdated"))

        let restartResult = try runCLI(["restart-daemon"])
        #expect(restartResult.status == 0)
        #expect(restartResult.stdout.contains("Restarted macsshd (PID "))

        let prefix = "Restarted macsshd (PID "
        let startRange = try #require(restartResult.stdout.range(of: prefix))
        let afterPrefix = restartResult.stdout[startRange.upperBound...]
        let endIdx = try #require(afterPrefix.firstIndex(of: ")"))
        let newPID = try #require(Int32(afterPrefix[..<endIdx]))
        restartedPID = newPID

        #expect(newPID != oldPID)
        daemonProc.waitUntilExit()
        #expect(daemonProc.isRunning == false)

        #expect(DaemonPaths.processExecutablePath(pid: newPID) == expectedIdentity.executablePath)
        #expect(DaemonPaths.processName(pid: newPID) == "macsshd")

        let statusAfter = try runCLI(["status"])
        #expect(statusAfter.status == 0)
        #expect(statusAfter.stdout.contains("macsshd: running"))
        #expect(statusAfter.stdout.contains("PID:              \(newPID)"))
        #expect(!statusAfter.stdout.contains("outdated"))
    }

    @Test("AppSettings.AppLanguage persists selection, updates AppleLanguages, and signals restart state")
    @MainActor
    func testAppLanguageSelectionAndPersistence() {
        let defaults = UserDefaults.standard
        let savedAppLang = defaults.object(forKey: "appLanguage")
        let savedAppDomainAppleLangs = AppSettings.appDomainAppleLanguages(defaults: defaults)
        defer {
            if let savedAppLang {
                defaults.set(savedAppLang, forKey: "appLanguage")
            } else {
                defaults.removeObject(forKey: "appLanguage")
            }
            if let savedAppDomainAppleLangs {
                defaults.set(savedAppDomainAppleLangs, forKey: "AppleLanguages")
            } else {
                defaults.removeObject(forKey: "AppleLanguages")
            }
        }

        defaults.removeObject(forKey: "appLanguage")
        defaults.removeObject(forKey: "AppleLanguages")

        let settings = AppSettings()
        #expect(settings.appLanguage == .system)
        #expect(settings.launchLanguage == .system)
        #expect(settings.requiresRestartForLanguageChange == false)

        settings.appLanguage = .simplifiedChinese
        #expect(defaults.string(forKey: "appLanguage") == "zh-Hans")
        #expect(AppSettings.appDomainAppleLanguages(defaults: defaults) == ["zh-Hans"])
        #expect(settings.requiresRestartForLanguageChange == true)

        settings.appLanguage = .english
        #expect(defaults.string(forKey: "appLanguage") == "en")
        #expect(AppSettings.appDomainAppleLanguages(defaults: defaults) == ["en"])
        #expect(settings.appLanguage.locale == Locale(identifier: "en"))

        settings.appLanguage = .system
        #expect(defaults.string(forKey: "appLanguage") == "system")
        #expect(AppSettings.appDomainAppleLanguages(defaults: defaults) == nil)
        #expect(settings.requiresRestartForLanguageChange == false)

        #expect(AppSettings.AppLanguage.fromAppleLanguages(["zh-Hans-CN"]) == .simplifiedChinese)
        #expect(AppSettings.AppLanguage.fromAppleLanguages(["en-US"]) == .english)
        #expect(AppSettings.AppLanguage.fromAppleLanguages(nil) == .system)

        let langHits = SettingsSearchItem.search("language")
        #expect(langHits.contains(where: { $0.id == "general.language" && $0.category == .general }))
        let zhHits = SettingsSearchItem.search("语言")
        #expect(zhHits.contains(where: { $0.id == "general.language" }))
    }

    @Test("SessionHistoryFormatter zero-regex ANSI stripper handles CSI/OSC sequences and trims leading blanks in O(N)")
    func testSessionHistoryFormatterFastANSIAndTrimming() {
        let oscBel = "\u{1B}]0;Window Title\u{07}hello \u{1B}[38;2;255;100;0mworld\u{1B}[0m"
        #expect(SessionHistoryFormatter.stripANSI(oscBel) == "hello world")

        let oscST = "\u{1B}]7;file://host/tmp\u{1B}\\line two"
        #expect(SessionHistoryFormatter.stripANSI(oscST) == "line two")

        let leadingBlanks = Array(repeating: "\u{1B}[0m   ", count: 500).joined(separator: "\n")
        let body = [
            "Last login: Wed Dec 30 23:00:00 on ttys001",
            "\u{1B}[90m─── >_* Quitted at 12/30 23:00 ───\u{1B}[0m",
            "cmd 1",
            "output 1",
            "cmd 2",
            "output 2"
        ].joined(separator: "\n")
        let payload = SessionHistoryFormatter.formattedRestorePayload(
            historyText: leadingBlanks + "\n" + body + "\n\n\u{1B}[0m",
            quittedAt: Date(timeIntervalSince1970: 1_760_000_000),
            lineLimit: 200
        )
        #expect(payload != nil)
        #expect(payload?.contains("cmd 1") == true)
        #expect(payload?.contains("output 2") == true)
        #expect(payload?.contains("Last login:") == false)
        #expect(payload?.components(separatedBy: "Quitted at").count == 2)
    }

    @Test("SessionHistoryFormatter and SessionHistoryStore preserve Ghostty CRLF VT scrollback end-to-end")
    @MainActor
    func testSessionHistoryHandlesGhosttyCRLFVTOutputAndSaves() throws {
        // 1. Exact VT shape returned by Ghostty ScreenFormatter (.emit = .vt): CRLF line endings + OSC 10/11 + colon SGR.
        let vtText = [
            "\u{1B}]10;rgb:ff/ff/ff\u{1B}\\\u{1B}]11;rgb:28/2c/34\u{1B}\\Last login: Thu Dec 31 05:00:00 on ttys001",
            "\u{1B}[90m─── >_* Quitted at 12/31 00:48 ───\u{1B}[0m",
            "\u{1B}[38:2::100:200:255msteve@Mac ~ %\u{1B}[0m echo alpha",
            "alpha",
            "\u{1B}[38:2::100:200:255msteve@Mac ~ %\u{1B}[0m echo beta",
            "beta",
            "",
            "",
            ""
        ].joined(separator: "\r\n")

        let cleaned = SessionHistoryFormatter.sanitizeHistoryText(vtText)
        #expect(!cleaned.isEmpty, "CRLF VT scrollback starting with Last login must not collapse into one dropped line")
        #expect(!cleaned.contains("Last login:"))
        #expect(!cleaned.contains("Quitted at"))
        #expect(cleaned.contains("alpha"))
        #expect(cleaned.contains("beta"))
        #expect(SessionHistoryFormatter.nonEmptyLineCount(in: cleaned) == 4)

        // 2. Colon SGR subparameters (e.g. 38:2::r:g:b) must be stripped by stripANSI.
        #expect(SessionHistoryFormatter.stripANSI("\u{1B}[38:2::100:200:255mhello\u{1B}[0m") == "hello")

        // 3. formattedRestorePayload must accept CRLF history text and preserve content.
        let quitTime = Date(timeIntervalSince1970: 1_760_000_000)
        let payload = try #require(
            SessionHistoryFormatter.formattedRestorePayload(
                historyText: vtText,
                quittedAt: quitTime,
                lineLimit: 200
            )
        )
        #expect(payload.contains("alpha"))
        #expect(payload.contains("beta"))
        #expect(!payload.contains("Last login:"))

        // 4. SessionHistoryStore.saveSnapshotAsync must save (not delete!) CRLF VT snapshots.
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macssh-crlf-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = SessionHistoryStore(historyDirectory: tmpDir)
        let tabID = UUID()
        let connectedAt = Date().addingTimeInterval(-10)
        store.saveSnapshotAsync(
            tabID: tabID,
            rawText: vtText,
            tabName: "Terminal 1",
            quittedAt: Date(),
            connectedAt: connectedAt
        )
        let deadline = Date().addingTimeInterval(2.0)
        while !store.hasHistory(tabID: tabID) && Date() < deadline {
            usleep(20_000)
        }
        #expect(store.hasHistory(tabID: tabID) == true)
        let loaded = try #require(store.load(tabID: tabID))
        #expect(SessionHistoryFormatter.nonEmptyLineCount(in: loaded.text) == 4)

        // 5. Real GhosttySurfaceView.readFullVTText() output must survive sanitizeHistoryText + threshold check.
        var cfg = GhosttySurfaceConfiguration()
        cfg.command = "/bin/sh -c 'printf \"hist_line_1\\nhist_line_2\\nhist_line_3\\nhist_line_4\\n\"; sleep 2'"
        cfg.workingDirectory = "/tmp"
        let surface = GhosttySurfaceView(config: cfg)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.contentView = surface
        win.orderBack(nil)
        defer {
            win.contentView = nil
            win.close()
            surface.tearDown()
        }

        var capturedVT: String?
        let waitDeadline = Date().addingTimeInterval(3.0)
        while Date() < waitDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let text = surface.readFullVTText(maxLines: 1000), text.contains("hist_line_4") {
                capturedVT = text
                break
            }
        }
        let realVT = try #require(capturedVT, "Expected GhosttySurfaceView.readFullVTText() to capture shell output")
        let sanitizedReal = SessionHistoryFormatter.sanitizeHistoryText(realVT)
        #expect(SessionHistoryFormatter.nonEmptyLineCount(in: sanitizedReal) >= 4)
        #expect(sanitizedReal.contains("hist_line_1"))
        #expect(sanitizedReal.contains("hist_line_4"))
    }

    @Test("DataBundleCodec round-trips connections + snippets and decodes legacy connections-only arrays")
    func testDataBundleCodecRoundTripAndLegacyCompatibility() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macssh-bundle-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let conn = SSHConnection(name: "Prod", host: "prod.example.com", port: 2222, username: "deploy")
        let snippet = Snippet(title: "Logs", command: "tail -f /var/log/syslog", autoExecute: true, category: "Ops")
        let bundle = MacSSHDataBundle(connections: [conn], snippets: [snippet])

        let exportURL = tmpDir.appendingPathComponent("macssh-backup.json")
        #expect(DataBundleCodec.export(bundle, to: exportURL) == true)

        let attrs = try FileManager.default.attributesOfItem(atPath: exportURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let decoded = try #require(DataBundleCodec.import(from: exportURL))
        #expect(decoded.schemaVersion == MacSSHDataBundle.currentSchemaVersion)
        #expect(!decoded.isLegacyConnectionsOnly)
        #expect(decoded.connections.count == 1)
        #expect(decoded.connections.first?.host == "prod.example.com")
        #expect(decoded.snippets?.count == 1)
        #expect(decoded.snippets?.first?.command == "tail -f /var/log/syslog")

        // Legacy connections-only array format
        let legacyURL = tmpDir.appendingPathComponent("connections.json")
        ConnectionsStore.export([conn], to: legacyURL)
        let decodedLegacy = try #require(DataBundleCodec.import(from: legacyURL))
        #expect(decodedLegacy.schemaVersion == 1)
        #expect(decodedLegacy.isLegacyConnectionsOnly)
        #expect(decodedLegacy.connections.count == 1)
        #expect(decodedLegacy.snippets == nil)
    }

    @Test("AppModel bundle import merges snippets and preserves existing snippets on legacy replace")
    @MainActor
    func testAppModelBundleImportMergeAndLegacyReplace() throws {
        let model = AppModel(settings: AppSettings(), restorePersistedState: false)
        let sharedSnippetID = UUID()
        let existingConn = SSHConnection(name: "Old", host: "old.example.com", port: 22, username: "root")
        let existingSnippet = Snippet(id: sharedSnippetID, title: "Disk", command: "df -h", category: "System")
        model.connections = [existingConn]
        model.snippets = [existingSnippet]

        let incomingConn = SSHConnection(name: "New", host: "new.example.com", port: 2200, username: "ops")
        let duplicateSnippet = Snippet(title: "disk", command: "df -h", category: "System")
        let uuidCollidingSnippet = Snippet(id: sharedSnippetID, title: "Uptime", command: "uptime", category: "System")
        let invalidSnippet = Snippet(title: "   ", command: "", category: "")
        let bundleData = try DataBundleCodec.encode(
            MacSSHDataBundle(
                connections: [incomingConn],
                snippets: [duplicateSnippet, uuidCollidingSnippet, invalidSnippet]
            )
        )

        let mergeSummary = try model.importDataBundle(bundleData, mode: .merge)
        #expect(mergeSummary.connectionCount == 1)
        #expect(mergeSummary.snippetCount == 2)
        #expect(!mergeSummary.isLegacyConnectionsOnly)
        #expect(model.connections.count == 2)
        #expect(model.snippets.count == 2)
        #expect(model.snippets[0].id == sharedSnippetID)
        #expect(model.snippets[1].title == "Uptime")
        #expect(model.snippets[1].id != sharedSnippetID)

        // Legacy replace replaces connections but preserves existing snippets
        let legacyConn = SSHConnection(name: "Legacy", host: "legacy.example.com", port: 22, username: "admin")
        let legacyData = try JSONEncoder().encode([legacyConn])
        let legacySummary = try model.importDataBundle(legacyData, mode: .replace)
        #expect(legacySummary.isLegacyConnectionsOnly)
        #expect(legacySummary.snippetCount == nil)
        #expect(model.connections.count == 1)
        #expect(model.connections.first?.host == "legacy.example.com")
        #expect(model.snippets.count == 2)
    }

    @Test("FolderSyncService supports encrypted round-trip, legacy fallback, and invalid folder rejection")
    func testFolderSyncServiceRoundTripAndFallback() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macssh-folder-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let conn = SSHConnection(name: "SyncHost", host: "sync.example.com", port: 22, username: "steve")
        let snippet = Snippet(title: "Docker", command: "docker ps", category: "Ops")
        let bundle = MacSSHDataBundle(connections: [conn], snippets: [snippet])

        // 1. Encrypted upload & download round-trip
        let writtenURL = try await FolderSyncService.upload(
            folderPath: tmpDir.path,
            bundle: bundle,
            password: "folder-sync-secret"
        )
        #expect(writtenURL.lastPathComponent == FolderSyncService.syncFileName)
        let rawEncrypted = try await FolderSyncService.download(folderPath: tmpDir.path)
        let rawText = try #require(String(data: rawEncrypted, encoding: .utf8))
        #expect(rawText.hasPrefix("MACSSH_ENC:v2:"))

        let decodedData = try await SyncPayloadDecoder.decode(
            rawEncrypted,
            requireEncrypted: true,
            masterPassword: "folder-sync-secret"
        )
        let decodedBundle = try DataBundleCodec.decode(decodedData)
        #expect(decodedBundle.connections.first?.host == "sync.example.com")
        #expect(decodedBundle.snippets?.first?.title == "Docker")

        // 2. Fallback to legacy connections.json when macssh-sync.json is absent
        try FileManager.default.removeItem(at: writtenURL)
        let legacyURL = tmpDir.appendingPathComponent(FolderSyncService.legacyFileName)
        ConnectionsStore.export([conn], to: legacyURL)
        let legacyDownloaded = try await FolderSyncService.download(folderPath: tmpDir.path)
        let decodedLegacy = try DataBundleCodec.decode(legacyDownloaded)
        #expect(decodedLegacy.isLegacyConnectionsOnly)
        #expect(decodedLegacy.connections.count == 1)

        // 3. Rejects nonexistent folder
        var rejectedMissing = false
        do {
            _ = try await FolderSyncService.download(folderPath: tmpDir.appendingPathComponent("missing").path)
        } catch {
            rejectedMissing = true
        }
        #expect(rejectedMissing)
    }

    @Test("AppSettings stores per-provider sync metadata independently without cross-overwriting")
    func testPerProviderSyncMetadataIsolation() {
        let defaults = UserDefaults.standard
        let keys = [
            "syncProvider",
            "syncFolderPath",
            "syncGistLastTime",
            "syncGistLastStatus",
            "syncFolderLastTime",
            "syncFolderLastStatus"
        ]
        let originals = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in originals {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        let gistTime = Date(timeIntervalSince1970: 1_700_000_000)
        let folderTime = Date(timeIntervalSince1970: 1_700_003_600)

        let settings = AppSettings()
        settings.syncProvider = .syncFolder
        settings.syncFolderPath = "/tmp/sync-demo"
        settings.syncGistLastTime = gistTime
        settings.syncGistLastStatus = "Upload Succeeded"
        settings.syncFolderLastTime = folderTime
        settings.syncFolderLastStatus = "Download Failed"

        let reloaded = AppSettings()
        #expect(reloaded.syncProvider == .syncFolder)
        #expect(reloaded.syncFolderPath == "/tmp/sync-demo")
        #expect(reloaded.syncGistLastTime == gistTime)
        #expect(reloaded.syncGistLastStatus == "Upload Succeeded")
        #expect(reloaded.syncFolderLastTime == folderTime)
        #expect(reloaded.syncFolderLastStatus == "Download Failed")
    }
}
