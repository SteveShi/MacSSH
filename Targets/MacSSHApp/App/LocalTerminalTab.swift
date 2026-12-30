import Foundation
import Observation
import SwiftUI
import MactermKit

@Observable
@MainActor
final class LocalTerminalTab: Identifiable {
    let id: UUID
    private(set) var daemonSessionKey: String
    /// Whether this tab's shell process is backed by `macsshd` (decided at tab creation or restart).
    var isDaemonBacked: Bool
    private weak var appSettings: AppSettings?
    @ObservationIgnored private var titleSyncTask: Task<Void, Never>?

    var name: String {
        didSet {
            guard name != oldValue, isDaemonBacked else { return }
            let sessionKey = daemonSessionKey
            let updatedTitle = name
            titleSyncTask?.cancel()
            titleSyncTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await DaemonClient.shared.setAttributes(
                    target: sessionKey,
                    attributes: ["title": updatedTitle]
                )
            }
        }
    }
    /// The actual NSView is owned here so it survives SwiftUI navigation.
    var surfaceView: GhosttySurfaceView
    let programStatusStore = TerminalProgramStatusStore()
    var isRenaming: Bool = false
    var hasCustomUserTitle: Bool = false
    var currentDirectoryPath: String? = NSHomeDirectory()
    var connectedAt: Date = Date()
    /// Whether the primary local shell process has exited.
    var isProcessExited: Bool = false
    /// Exit code reported when the primary local shell process exited, if known.
    var exitCode: Int32? = nil
    /// Timestamp when the primary local shell process exited.
    var exitedAt: Date? = nil
    /// Tracks whether the child process was observed alive at least once,
    /// preventing false exit detection while the PTY is still spawning.
    var hasObservedLiveProcess: Bool = false

    var isTerminalActive: Bool {
        !isProcessExited
    }
    var showInspector: Bool = UserDefaults.standard.object(forKey: "showLocalInspector") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(showInspector, forKey: "showLocalInspector")
        }
    }
    var inspectorTab: InspectorTab = .snippets

    // Split terminal support
    var isSplit: Bool = false
    var splitDirection: SessionTab.SplitDirection = .right
    var splitSurface: GhosttySurfaceView?
    var isSplitDaemonBacked: Bool = false
    private(set) var splitSessionKey: String?
    @ObservationIgnored private var primaryCompletionAttachment: TerminalCompletionAttachment?
    @ObservationIgnored private var splitCompletionAttachment: TerminalCompletionAttachment?

    /// Returns the currently focused terminal surface (split pane if first responder, else primary).
    var activeSurface: GhosttySurfaceView {
        if let splitSurface,
           let firstResponder = splitSurface.window?.firstResponder as? NSView,
           firstResponder === splitSurface || firstResponder.isDescendant(of: splitSurface) {
            return splitSurface
        }
        return surfaceView
    }

    static func makeSurfaceConfig(
        sessionKey: String,
        title: String,
        workingDirectory: String?,
        fallbackCommand: String? = nil,
        historyTabID: UUID? = nil,
        historyLineLimit: Int? = nil,
        settings: AppSettings
    ) -> (config: GhosttySurfaceConfiguration, isDaemonBacked: Bool) {
        var config = GhosttySurfaceConfiguration()
        config.fontSize = Float(settings.fontSize)
        let enableHook = settings.commandCompletionEnabled && settings.localShellCompletionHookEnabled
        config.environmentVariables = LocalShellEnvironment.make(enableCompletionHook: enableHook)
        let resolvedCwd = workingDirectory ?? NSHomeDirectory()
        config.workingDirectory = resolvedCwd
        if settings.keepLocalSessionsAlive,
           let bridge = DaemonClient.bridgeCommand(
               sessionKey: sessionKey,
               title: title,
               workingDirectory: resolvedCwd,
               historyTabID: historyTabID,
               historyLineLimit: historyLineLimit
           ) {
            config.command = bridge
            return (config, true)
        } else {
            config.command = fallbackCommand
            return (config, false)
        }
    }

    init(
        id: UUID = UUID(),
        daemonSessionKey: String? = nil,
        name: String,
        surfaceView: GhosttySurfaceView,
        isDaemonBacked: Bool = false,
        initialWorkingDirectory: String? = nil,
        settings: AppSettings? = nil
    ) {
        self.id = id
        self.daemonSessionKey = daemonSessionKey ?? id.uuidString
        self.name = name
        self.surfaceView = surfaceView
        self.isDaemonBacked = isDaemonBacked
        self.currentDirectoryPath = initialWorkingDirectory ?? NSHomeDirectory()
        self.appSettings = settings
        let resolvedSettings = settings ?? AppSettings()
        GhosttyTerminalView.applyTerminalConfig(
            to: surfaceView,
            fontName: resolvedSettings.fontName,
            fontSize: resolvedSettings.fontSize,
            theme: resolvedSettings.theme,
            vibrancyEnabled: resolvedSettings.vibrancyEnabled,
            appSettings: resolvedSettings
        )
        setupMenuBuilder(for: surfaceView, localTab: self)
        configureSurfaceEvents(for: surfaceView, isSplitSurface: false)
    }

    func split(direction: SessionTab.SplitDirection) {
        if isSplit {
            closeSplit(killDaemonSession: isSplitDaemonBacked)
        }
        let settings = appSettings ?? AppSettings()
        let newSplitKey = "\(daemonSessionKey)-split-\(UUID().uuidString.lowercased())"
        let built = Self.makeSurfaceConfig(
            sessionKey: newSplitKey,
            title: "\(name) (Split)",
            workingDirectory: currentDirectoryPath,
            settings: settings
        )

        let surface = GhosttySurfaceView(config: built.config)
        GhosttyTerminalView.applyTerminalConfig(
            to: surface,
            fontName: settings.fontName,
            fontSize: settings.fontSize,
            theme: settings.theme,
            vibrancyEnabled: settings.vibrancyEnabled,
            appSettings: settings
        )
        setupMenuBuilder(for: surface, localTab: self)
        configureSurfaceEvents(for: surface, isSplitSurface: true)
        self.splitSurface = surface
        self.splitSessionKey = built.isDaemonBacked ? newSplitKey : nil
        self.isSplitDaemonBacked = built.isDaemonBacked
        self.splitDirection = direction
        self.isSplit = true
    }

    func closeSplit(killDaemonSession: Bool = true) {
        splitCompletionAttachment?.tearDown()
        splitCompletionAttachment = nil
        let shouldKill = killDaemonSession && isSplitDaemonBacked
        let targetKey = self.splitSessionKey
        let oldSplit = self.splitSurface
        self.isSplit = false
        self.isSplitDaemonBacked = false
        self.splitSessionKey = nil
        self.splitSurface = nil
        oldSplit?.tearDown()
        if shouldKill, let targetKey {
            Task {
                await DaemonClient.shared.closeSession(target: targetKey)
            }
        }
    }

    /// Replaces an exited (or running) primary local surface with a fresh shell session.
    /// Preserves `macsshd` persistence when `keepLocalSessionsAlive` is enabled.
    func restart(restoreHistory: Bool = false) {
        let settings = appSettings ?? AppSettings()
        let previousDaemonKey: String? = (isDaemonBacked && !isProcessExited) ? daemonSessionKey : nil
        if previousDaemonKey != nil {
            self.daemonSessionKey = UUID().uuidString
        }

        let willUseDaemon = settings.keepLocalSessionsAlive
            && DaemonClient.bridgeCommand(
                sessionKey: daemonSessionKey,
                title: name,
                workingDirectory: currentDirectoryPath
            ) != nil

        var restoreCmd: String? = nil
        var historyTabID: UUID? = nil
        var historyLineLimit: Int? = nil
        if restoreHistory && settings.restoreLocalTerminalHistory {
            if willUseDaemon {
                if SessionHistoryStore.shared.hasHistory(tabID: id) {
                    historyTabID = id
                    historyLineLimit = settings.scrollbackHistoryLimit
                }
            } else if let (historyText, meta) = SessionHistoryStore.shared.load(tabID: id) {
                restoreCmd = SessionHistoryStore.prepareHistoryRestoreCommand(
                    tabID: id,
                    historyText: historyText,
                    quittedAt: meta.quittedAt,
                    lineLimit: settings.scrollbackHistoryLimit
                )
            }
        }

        let built = Self.makeSurfaceConfig(
            sessionKey: daemonSessionKey,
            title: name,
            workingDirectory: currentDirectoryPath,
            fallbackCommand: restoreCmd,
            historyTabID: historyTabID,
            historyLineLimit: historyLineLimit,
            settings: settings
        )

        let newSurface = GhosttySurfaceView(config: built.config)
        GhosttyTerminalView.applyTerminalConfig(
            to: newSurface,
            fontName: settings.fontName,
            fontSize: settings.fontSize,
            theme: settings.theme,
            vibrancyEnabled: settings.vibrancyEnabled,
            appSettings: settings
        )
        setupMenuBuilder(for: newSurface, localTab: self)
        configureSurfaceEvents(for: newSurface, isSplitSurface: false)

        let oldSurface = self.surfaceView
        oldSurface.onEvent = nil
        primaryCompletionAttachment?.tearDown()
        primaryCompletionAttachment = nil

        self.isDaemonBacked = built.isDaemonBacked
        self.isProcessExited = false
        self.exitCode = nil
        self.exitedAt = nil
        self.hasObservedLiveProcess = false
        self.connectedAt = Date()
        self.programStatusStore.reset()
        self.surfaceView = newSurface

        oldSurface.tearDown()
        if let previousDaemonKey {
            Task {
                await DaemonClient.shared.closeSession(target: previousDaemonKey)
            }
        }
    }

    /// Marks the primary local shell process as exited without discarding terminal output.
    func markProcessExited(exitCode: Int32? = nil, at date: Date = Date()) {
        if let exitCode {
            self.exitCode = exitCode
        }
        if !self.isProcessExited {
            self.isProcessExited = true
            self.exitedAt = date
        }
        self.programStatusStore.reset()
    }

    /// Updates liveness observed by `LocalProcessMonitor` to catch clean exits
    /// even when Ghostty suppresses `GHOSTTY_ACTION_SHOW_CHILD_EXITED`.
    func recordProcessLiveness(isAlive: Bool, at date: Date = Date()) {
        if isAlive {
            hasObservedLiveProcess = true
        } else if hasObservedLiveProcess && !isProcessExited {
            markProcessExited(exitCode: nil, at: date)
        }
    }

    // MARK: - Shell Integration Events

    func configureSurfaceEvents(for surface: GhosttySurfaceView, isSplitSurface: Bool = false) {
        let attachment = TerminalCompletionAttachment(
            surface: surface,
            isRemoteSession: false,
            settings: appSettings,
            remoteSFTPViewModel: nil,
            workingDirectoryProvider: { [weak self] in
                self?.currentDirectoryPath ?? NSHomeDirectory()
            }
        )
        if isSplitSurface {
            splitCompletionAttachment?.tearDown()
            splitCompletionAttachment = attachment
        } else {
            primaryCompletionAttachment?.tearDown()
            primaryCompletionAttachment = attachment
        }

        surface.onEvent = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.handleTerminalEvent(event, isSplitSurface: isSplitSurface)
            }
        }
    }

    func handleTerminalEvent(_ event: GhosttyTerminalEvent, isSplitSurface: Bool) {
        let shellIntegrationEnabled = appSettings?.shellIntegrationEnabled
            ?? (UserDefaults.standard.object(forKey: "shellIntegrationEnabled") as? Bool ?? true)
        let commandCompletionNotification = appSettings?.commandCompletionNotification
            ?? (UserDefaults.standard.object(forKey: "commandCompletionNotification") as? Bool ?? true)
        switch event {
        case .currentDirectoryChanged(let rawURL):
            guard shellIntegrationEnabled, !isSplitSurface else { return }
            let path = SessionTab.extractPath(from: rawURL)
            guard !path.isEmpty else { return }
            self.currentDirectoryPath = path

        case .titleChanged(let title), .tabTitleChanged(let title):
            guard shellIntegrationEnabled, !isSplitSurface else { return }
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !self.isRenaming && !self.hasCustomUserTitle {
                self.name = trimmed
            }

        case .commandFinished(let exitCode, let durationNs):
            self.programStatusStore.clearWorkingOnCommandFinished()
            guard shellIntegrationEnabled, commandCompletionNotification else { return }
            let durationSeconds = Double(durationNs) / 1_000_000_000.0
            guard durationSeconds >= 5.0 else { return }
            let formattedDuration: String
            if durationSeconds < 60.0 {
                formattedDuration = String(format: "%.1fs", durationSeconds)
            } else {
                formattedDuration = String(format: "%dm %ds", Int(durationSeconds) / 60, Int(durationSeconds) % 60)
            }
            let message = exitCode == 0
                ? String(localized: "Command completed (\(formattedDuration))")
                : String(localized: "Command failed with code \(exitCode) (\(formattedDuration))")
            ToastManager.shared.show(message, preset: exitCode == 0 ? .done : .error)

        case .bell, .desktopNotification:
            break

        case .childExited(let code):
            if isSplitSurface {
                self.closeSplit(killDaemonSession: false)
            } else {
                self.markProcessExited(exitCode: Int32(bitPattern: code))
            }

        case .programStatus(let report):
            if let transition = self.programStatusStore.apply(report) {
                let appLabel = !transition.report.app.isEmpty ? transition.report.app : (!transition.report.title.isEmpty ? transition.report.title : self.name)
                if transition.report.state == .blocked {
                    ToastManager.shared.show(
                        String(localized: "\(appLabel) needs input"),
                        message: transition.report.message.isEmpty ? nil : transition.report.message,
                        preset: .warning,
                        duration: 4.0
                    )
                } else if transition.report.state == .error && !transition.report.message.isEmpty {
                    ToastManager.shared.show(
                        String(localized: "\(appLabel) error"),
                        message: transition.report.message,
                        preset: .error,
                        duration: 4.0
                    )
                }
            }

        case .progressReport(let report):
            self.programStatusStore.applyProgress(report)

        case .secureInputChanged, .shellEditState:
            let targetAttachment = isSplitSurface ? splitCompletionAttachment : primaryCompletionAttachment
            targetAttachment?.handleTerminalEvent(event)

        case .hoverLink(let url):
            self.programStatusStore.hoveredLink = url
        }
    }
}
