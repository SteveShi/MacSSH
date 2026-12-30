import Foundation
import Testing
@testable import MacSSH

@Suite("Finder Integration")
struct FinderIntegrationTests {
    @Test("Parses valid macssh://open-local URLs including spaces and CJK")
    func parsesValidOpenLocalURLs() throws {
        var components = URLComponents()
        components.scheme = "macssh"
        components.host = "open-local"
        components.queryItems = [
            URLQueryItem(name: "path", value: "/Users/test/My Folder/中文目录")
        ]
        let url = try #require(components.url)
        #expect(AppModel.parseOpenLocalDirectoryURL(url) == "/Users/test/My Folder/中文目录")
    }

    @Test("Rejects malformed, empty, or NUL-bearing open-local URLs")
    func rejectsMalformedOpenLocalURLs() throws {
        let wrongScheme = try #require(URL(string: "https://open-local?path=/tmp"))
        let wrongHost = try #require(URL(string: "macssh://connect?path=/tmp"))
        let emptyPath = try #require(URL(string: "macssh://open-local?path="))
        let nulPath = try #require(URL(string: "macssh://open-local?path=/tmp/%00evil"))

        #expect(AppModel.parseOpenLocalDirectoryURL(wrongScheme) == nil)
        #expect(AppModel.parseOpenLocalDirectoryURL(wrongHost) == nil)
        #expect(AppModel.parseOpenLocalDirectoryURL(emptyPath) == nil)
        #expect(AppModel.parseOpenLocalDirectoryURL(nulPath) == nil)
    }

    @Test("Resolves existing directories and maps regular files to parent directories")
    func resolvesExistingDirectoryPaths() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macssh-finder-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tempFile = tempDir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: tempFile)

        let expectedDir = tempDir.standardizedFileURL.path
        #expect(AppModel.resolveExistingDirectoryPath(from: tempDir.path) == expectedDir)
        #expect(AppModel.resolveExistingDirectoryPath(from: tempFile.path) == expectedDir)
        #expect(AppModel.resolveExistingDirectoryPath(from: tempDir.appendingPathComponent("missing").path) == nil)
        #expect(AppModel.resolveExistingDirectoryPath(from: "/tmp/\0bad") == nil)
    }

    @MainActor
    @Test("open-local URLs never parse as SSH connect URLs")
    func openLocalDoesNotTriggerConnectURL() throws {
        let url = try #require(URL(string: "macssh://open-local?path=/tmp"))
        #expect(AppModel.parseConnectURL(url) == nil)
    }

    @Test("NSServices entry declares NSRequiredContext without conflicting NSSendTypes")
    func servicesPlistMatchesFinderContract() throws {
        let services = try #require(Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]])
        let entry = try #require(services.first { ($0["NSMessage"] as? String) == "openDirectoryFromService" })
        #expect(entry["NSRequiredContext"] as? [String: Any] != nil, "NSRequiredContext must be present so Finder lists the service by default")
        let fileTypes = try #require(entry["NSSendFileTypes"] as? [String])
        #expect(fileTypes.contains("public.folder"))
        #expect(entry["NSSendTypes"] == nil, "File-type Finder services should not set conflicting NSSendTypes")
    }

    @Test("MacSSHFinderExtension binary does not assert MainActor executor in FinderSync XPC action")
    func finderExtensionHasNoMainExecutorCheck() throws {
        let appexURL = try #require(
            Bundle.main.builtInPlugInsURL?.appendingPathComponent("MacSSHFinderExtension.appex")
        )
        let macOSDir = appexURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let binaries = try FileManager.default.contentsOfDirectory(
            at: macOSDir,
            includingPropertiesForKeys: nil
        )
        #expect(!binaries.isEmpty)

        var combinedSymbols = ""
        for binaryURL in binaries {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/nm")
            proc.arguments = ["-u", binaryURL.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = Pipe()
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            combinedSymbols.append(String(decoding: data, as: UTF8.self))
        }
        #expect(!combinedSymbols.isEmpty)
        #expect(!combinedSymbols.contains("swift_task_isCurrentExecutor"), "FinderSync XPC callbacks execute off-main; Swift 6 MainActor check crashes on click")
        #expect(!combinedSymbols.contains("_checkExpectedExecutor"), "FinderSync XPC callbacks execute off-main; Swift 6 Debug MainActor check crashes on click")
    }
}
