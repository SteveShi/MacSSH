import Foundation
import Testing
import TermCompleteKit
@testable import MacSSH

@Suite("Terminal Completion Integration")
struct TerminalCompletionIntegrationTests {
    @MainActor
    @Test("MacSSHCompletionManager loads full offline Fig spec database")
    func loadsBundledCompletionDatabase() throws {
        let meta = try #require(MacSSHCompletionManager.shared.metadata())
        #expect(meta.commandCount >= 600)
        #expect(meta.subcommandCount >= 10_000)
    }

    @Test("LocalShellEnvironment toggles ZDOTDIR completion hook cleanly")
    func togglesCompletionHookEnvironment() {
        let withHook = LocalShellEnvironment.make(enableCompletionHook: true)
        #expect(withHook["TERMCOMPLETEKIT_HOOK_FILE"] != nil)

        let withoutHook = LocalShellEnvironment.make(enableCompletionHook: false)
        #expect(withoutHook["TERMCOMPLETEKIT_HOOK_FILE"] == nil)
    }

    @MainActor
    @Test("MacSSHCompletionManager engine completes CLI specs and built-in snippets")
    func completesSpecsAndSnippets() async {
        let engine = MacSSHCompletionManager.shared.makeEngine(remoteSFTPViewModel: nil)
        // Wait briefly for async custom provider registration
        try? await Task.sleep(nanoseconds: 50_000_000)

        let gitResults = await engine.complete(
            CompletionRequest(rawLine: "git che", workingDirectory: NSHomeDirectory())
        )
        #expect(gitResults.contains { $0.insertText == "checkout" })

        let dockerResults = await engine.complete(
            CompletionRequest(rawLine: "docker ps", workingDirectory: NSHomeDirectory())
        )
        #expect(!dockerResults.isEmpty)
    }
}
