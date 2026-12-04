import Testing
import Foundation
@testable import MacSSH

@Suite("MacSSH Security & Regression Tests")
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
}
