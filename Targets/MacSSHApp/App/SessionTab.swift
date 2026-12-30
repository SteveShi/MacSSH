import Foundation
import SwiftUI
import Observation
import MactermKit

enum InspectorTab: String, CaseIterable, Identifiable, Sendable {
    case sftp
    case monitor
    case snippets
    
    var id: String { self.rawValue }
    
    var title: String {
        switch self {
        case .sftp:
            return String(localized: "SFTP")
        case .monitor:
            return String(localized: "Monitor")
        case .snippets:
            return String(localized: "Snippets")
        }
    }
}

@Observable
@MainActor
final class SessionTab: Identifiable {
    let id: UUID
    var connection: SSHConnection
    let terminalModel: TerminalSessionViewModel
    let programStatusStore = TerminalProgramStatusStore()
    var showInspector: Bool = UserDefaults.standard.object(forKey: "showRemoteInspector") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showInspector, forKey: "showRemoteInspector")
        }
    }
    var inspectorTab: InspectorTab = .sftp

    /// Cached surface view — created on first access and live for the tab lifetime.
    /// This ensures the SSH process (PTY) survives sidebar navigation in SwiftUI.
    var cachedSurface: GhosttySurfaceView?
    @ObservationIgnored private var primaryCompletionAttachment: TerminalCompletionAttachment?
    @ObservationIgnored private var splitCompletionAttachment: TerminalCompletionAttachment?

    /// Connection timestamp for terminal duration tracking.
    var connectedAt: Date = Date()

    /// Tracks active SwiftUI view mounts so overlapping branch/window teardowns
    /// cannot deactivate a live tab's monitoring or surface occlusion state.
    private(set) var activeMountTokens: Set<UUID> = []

    var isMounted: Bool {
        !activeMountTokens.isEmpty
    }

    func activateMount(_ token: UUID) {
        activeMountTokens.insert(token)
        cachedSurface?.setOccluded(false)
        splitSurface?.setOccluded(false)
        programStatusStore.acknowledgeDoneStatuses()
        terminalModel.setMonitoringVisible(true)
    }

    func deactivateMount(_ token: UUID) {
        activeMountTokens.remove(token)
        guard activeMountTokens.isEmpty else { return }
        primaryCompletionAttachment?.dismiss()
        splitCompletionAttachment?.dismiss()
        cachedSurface?.setOccluded(true)
        splitSurface?.setOccluded(true)
        terminalModel.setMonitoringVisible(false)
    }

    /// Whether the remote child process (ssh/expect) has exited.
    var isProcessExited: Bool = false

    /// Indicates whether the interactive terminal session is active and responsive.
    var isTerminalActive: Bool {
        cachedSurface != nil && !isProcessExited
    }

    /// Current remote working directory reported via OSC 7.
    var currentRemotePath: String?

    /// Dynamic title set by remote shell (OSC 0 / OSC 2) or manual override.
    var customTitle: String?

    var title: String {
        customTitle ?? connection.name
    }

    // Split terminal support
    var isSplit: Bool = false
    var splitDirection: SplitDirection = .right
    var splitSurface: GhosttySurfaceView?

    private weak var appSettings: AppSettings?

    enum SplitDirection: Sendable {
        case right, left, down, up
    }

    init(connection: SSHConnection, settings: AppSettings? = nil) {
        self.id = UUID()
        self.connection = connection
        self.appSettings = settings
        let resolvedSettings = settings ?? AppSettings()
        let model = TerminalSessionViewModel(connection: connection)
        model.settings = resolvedSettings
        model.sftpViewModel.settings = resolvedSettings
        self.terminalModel = model
    }

    /// Updates this tab's connection metadata and reloads credentials/config on its view model.
    func updateConnection(_ updated: SSHConnection) {
        self.connection = updated
        self.terminalModel.updateConnection(updated)
    }

    /// Returns the currently focused terminal surface (split pane if first responder, else primary).
    var activeSurface: GhosttySurfaceView? {
        if let splitSurface,
           let firstResponder = splitSurface.window?.firstResponder as? NSView,
           firstResponder === splitSurface || firstResponder.isDescendant(of: splitSurface) {
            return splitSurface
        }
        return cachedSurface
    }

    func split(direction: SplitDirection) {
        if isSplit {
            closeSplit()
        }
        let settings = appSettings ?? AppSettings()
        let helper = GhosttyTerminalView(tab: self, settings: settings)
        let config = helper.configuration
        let surface = GhosttySurfaceView(config: config)
        GhosttyTerminalView.applyTerminalConfig(
            to: surface,
            fontName: settings.fontName,
            fontSize: settings.fontSize,
            theme: settings.theme,
            vibrancyEnabled: settings.vibrancyEnabled,
            connectionTheme: connection.themeName,
            appSettings: settings
        )
        setupMenuBuilder(for: surface, sshTab: self)
        configureSurfaceEvents(for: surface, isSplitSurface: true)
        surface.setOccluded(!self.isMounted)

        self.splitSurface = surface
        self.splitDirection = direction
        self.isSplit = true
    }

    func closeSplit() {
        splitCompletionAttachment?.tearDown()
        splitCompletionAttachment = nil
        let oldSplit = self.splitSurface
        self.isSplit = false
        self.splitSurface = nil
        oldSplit?.tearDown()
    }

    // MARK: - Shell Integration Events

    func configureSurfaceEvents(for surface: GhosttySurfaceView, isSplitSurface: Bool = false) {
        let attachment = TerminalCompletionAttachment(
            surface: surface,
            isRemoteSession: true,
            settings: appSettings,
            remoteSFTPViewModel: terminalModel.sftpViewModel,
            workingDirectoryProvider: { [weak self] in
                self?.currentRemotePath ?? "."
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

    private func handleTerminalEvent(_ event: GhosttyTerminalEvent, isSplitSurface: Bool) {
        let shellIntegrationEnabled = appSettings?.shellIntegrationEnabled
            ?? (UserDefaults.standard.object(forKey: "shellIntegrationEnabled") as? Bool ?? true)
        let commandCompletionNotification = appSettings?.commandCompletionNotification
            ?? (UserDefaults.standard.object(forKey: "commandCompletionNotification") as? Bool ?? true)
        switch event {
        case .currentDirectoryChanged(let rawURL):
            guard shellIntegrationEnabled, !isSplitSurface else { return }
            let path = Self.extractPath(from: rawURL)
            guard !path.isEmpty else { return }
            self.currentRemotePath = path
            self.terminalModel.sftpViewModel.navigateTo(path: path)

        case .titleChanged(let title), .tabTitleChanged(let title):
            guard shellIntegrationEnabled, !isSplitSurface else { return }
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                self.customTitle = trimmed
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

        case .childExited:
            if isSplitSurface {
                self.closeSplit()
            } else {
                self.programStatusStore.reset()
                self.isProcessExited = true
            }

        case .programStatus(let report):
            if let transition = self.programStatusStore.apply(report) {
                let defaultName = self.customTitle ?? self.connection.name
                let appLabel = !transition.report.app.isEmpty ? transition.report.app : (!transition.report.title.isEmpty ? transition.report.title : defaultName)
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

    static func extractPath(from urlString: String) -> String {
        if let url = URL(string: urlString), url.scheme == "file" {
            return url.path
        }
        if urlString.hasPrefix("file://") {
            let withoutPrefix = urlString.dropFirst(7)
            if let slashIndex = withoutPrefix.firstIndex(of: "/") {
                return String(withoutPrefix[slashIndex...])
            }
        }
        return urlString
    }
}

