import AppKit
import Foundation
import MactermKit
import TermCompleteKit

/// Shared manager owning the compiled Fig Spec SQLite database and online updater.
@MainActor
final class MacSSHCompletionManager {
    static let shared = MacSSHCompletionManager()

    let database: CompletionDatabase
    let updater: CompletionDatabaseUpdater
    private let sharedHistory: ShellHistoryGenerator

    private init() {
        self.database = CompletionDatabase()
        self.updater = CompletionDatabaseUpdater(database: database)
        self.sharedHistory = ShellHistoryGenerator()
    }

    func metadata() -> CompletionDatabaseMetadata? {
        database.metadata()
    }

    func updateDatabase(force: Bool = false) async throws -> CompletionDatabaseUpdateResult {
        try await updater.checkAndUpdate(force: force)
    }

    func makeEngine(remoteSFTPViewModel: SFTPViewModel? = nil) -> CompletionEngine {
        let engine = CompletionEngine(database: database, historyGenerator: sharedHistory)
        let customProvider = MacSSHCustomCompletionProvider()
        let remoteProvider: RemotePathProvider? = remoteSFTPViewModel.map {
            MacSSHRemotePathProvider(sftpViewModel: $0)
        }
        Task {
            await engine.setCustomProviders([customProvider])
            if let remoteProvider {
                await engine.setRemotePathProvider(remoteProvider)
            }
        }
        return engine
    }
}

/// Injects MacSSH saved Snippets and SSH Connections into TermCompleteKit candidates.
struct MacSSHCustomCompletionProvider: CustomCompletionProvider {
    func completions(
        for segment: ParsedCommandSegment,
        request: CompletionRequest
    ) async -> [CompletionItem] {
        var results: [CompletionItem] = []

        // 1. Saved SSH connections when typing `ssh `, `scp `, `sftp `, or `rsync `
        if let cmd = segment.commandName?.lowercased(),
           ["ssh", "scp", "sftp", "rsync"].contains(cmd),
           (segment.effectiveTokens.count >= 2 || segment.isNewToken) {
            let connections = ConnectionsStore.load()
            for conn in connections {
                let target = conn.username.isEmpty ? conn.host : "\(conn.username)@\(conn.host)"
                let matchScore = max(
                    FuzzyMatcher.score(query: segment.activeToken, candidate: conn.name) ?? -1,
                    FuzzyMatcher.score(query: segment.activeToken, candidate: target) ?? -1
                )
                guard matchScore >= 0 else { continue }
                results.append(
                    CompletionItem(
                        id: "macssh-conn:\(conn.id.uuidString)",
                        title: conn.name,
                        insertText: target,
                        description: target,
                        kind: .host,
                        appendSpace: true,
                        score: matchScore + 75
                    )
                )
            }
        }

        // 2. Saved Snippets matching at start of command line
        let trimmedLine = request.rawLine.trimmingCharacters(in: .whitespaces)
        if !trimmedLine.isEmpty && trimmedLine.count >= 2 {
            let snippets = SnippetStore.load()
            for snippet in snippets {
                let titleScore = FuzzyMatcher.score(query: trimmedLine, candidate: snippet.title) ?? -1
                let cmdScore = FuzzyMatcher.score(query: trimmedLine, candidate: snippet.command) ?? -1
                let best = max(titleScore, cmdScore)
                guard best >= 450 else { continue }
                results.append(
                    CompletionItem(
                        id: "macssh-snippet:\(snippet.id.uuidString)",
                        title: snippet.command,
                        insertText: snippet.command,
                        description: snippet.title,
                        kind: .snippet,
                        appendSpace: false,
                        score: best + 25
                    )
                )
            }
        }

        return results
    }
}

/// Bridges `SFTPViewModel` to `TermCompleteKit`'s `RemotePathProvider` protocol.
final class MacSSHRemotePathProvider: RemotePathProvider, @unchecked Sendable {
    private weak var sftpViewModel: SFTPViewModel?

    init(sftpViewModel: SFTPViewModel) {
        self.sftpViewModel = sftpViewModel
    }

    func listDirectory(at remotePath: String) async throws -> [RemoteDirectoryEntry] {
        guard let vm = sftpViewModel else { return [] }
        return try await vm.listDirectoryForCompletion(at: remotePath)
    }
}

/// Bridges a `GhosttySurfaceView` to `TermCompleteKitUI`'s `TerminalCompletionHost`.
@MainActor
final class GhosttyCompletionHostAdapter: TerminalCompletionHost {
    private weak var surface: GhosttySurfaceView?
    private let workingDirectoryProvider: @MainActor () -> String
    let isRemoteSession: Bool

    init(
        surface: GhosttySurfaceView,
        isRemoteSession: Bool,
        workingDirectoryProvider: @escaping @MainActor () -> String
    ) {
        self.surface = surface
        self.isRemoteSession = isRemoteSession
        self.workingDirectoryProvider = workingDirectoryProvider
    }

    var completionHostWindow: NSWindow? {
        guard let surface, !surface.isOccluded else { return nil }
        return surface.window
    }

    var isCompletionHostAltScreen: Bool {
        surface?.isAltScreen ?? false
    }

    var isCompletionHostSecureInput: Bool {
        surface?.isSecureInput ?? false
    }

    var isCompletionHostReadOnly: Bool {
        surface?.isReadOnly ?? true
    }

    var hasCompletionHostMarkedText: Bool {
        surface?.hasMarkedText() ?? false
    }

    var currentWorkingDirectory: String {
        workingDirectoryProvider()
    }

    func completionCursorRectInScreen() -> NSRect? {
        surface?.cursorRectInScreen()
    }

    func readCompletionCursorLineText() -> (line: String, cursorColumn: Int)? {
        surface?.readCursorLineText()
    }

    func insertCompletionText(_ text: String) {
        surface?.writeText(text)
    }

    func sendCompletionBackspaces(count: Int) {
        guard count > 0 else { return }
        surface?.writeText(String(repeating: "\u{7f}", count: count))
    }
}

/// Attaches a `CompletionSessionController` to a `GhosttySurfaceView` lifecycle.
@MainActor
final class TerminalCompletionAttachment {
    private let adapter: GhosttyCompletionHostAdapter
    private let controller: CompletionSessionController
    private weak var surface: GhosttySurfaceView?
    private weak var appSettings: AppSettings?
    private var settingsObserver: NSObjectProtocol?

    init(
        surface: GhosttySurfaceView,
        isRemoteSession: Bool,
        settings: AppSettings?,
        remoteSFTPViewModel: SFTPViewModel? = nil,
        workingDirectoryProvider: @escaping @MainActor () -> String
    ) {
        self.surface = surface
        self.appSettings = settings
        self.adapter = GhosttyCompletionHostAdapter(
            surface: surface,
            isRemoteSession: isRemoteSession,
            workingDirectoryProvider: workingDirectoryProvider
        )
        let engine = MacSSHCompletionManager.shared.makeEngine(remoteSFTPViewModel: remoteSFTPViewModel)
        self.controller = CompletionSessionController(host: adapter, engine: engine)
        self.controller.isEnabled = settings?.commandCompletionEnabled
            ?? (UserDefaults.standard.object(forKey: "commandCompletionEnabled") as? Bool ?? true)

        surface.keyEventInterceptor = { [weak controller] _, event in
            controller?.handleKeyDown(event) ?? false
        }
        surface.onKeyInputCommitted = { [weak controller] _, event in
            controller?.handleKeyInputCommitted(event)
        }

        self.settingsObserver = NotificationCenter.default.addObserver(
            forName: .commandCompletionSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let enabled = self.appSettings?.commandCompletionEnabled
                    ?? (UserDefaults.standard.object(forKey: "commandCompletionEnabled") as? Bool ?? true)
                self.controller.isEnabled = enabled
            }
        }
    }

    func handleTerminalEvent(_ event: GhosttyTerminalEvent) {
        switch event {
        case .shellEditState(let payload):
            controller.handleShellEditState(payload: payload)
        case .secureInputChanged(let enabled):
            if enabled {
                controller.dismiss()
            }
        case .childExited:
            controller.dismiss()
        default:
            break
        }
    }

    func dismiss() {
        controller.dismiss()
    }

    func tearDown() {
        if let observer = settingsObserver {
            NotificationCenter.default.removeObserver(observer)
            settingsObserver = nil
        }
        surface?.keyEventInterceptor = nil
        surface?.onKeyInputCommitted = nil
        controller.tearDown()
    }
}
