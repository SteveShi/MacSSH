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
}
