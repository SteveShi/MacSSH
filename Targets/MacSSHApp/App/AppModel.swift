import Foundation
import SwiftUI
import Observation
import MactermKit
import SSH2Kit

enum SidebarItem: Hashable, Identifiable {
    case localTab(UUID)
    case connection(SSHConnection.ID)
    
    var id: String {
        switch self {
        case .localTab(let id): return "local-\(id.uuidString)"
        case .connection(let id): return id.uuidString
        }
    }
    
    var isLocalTerminal: Bool {
        if case .localTab = self { return true }
        return false
    }
}

enum ImportMode: Sendable {
    case merge
    case replace
}

@Observable
@MainActor
final class AppModel {
    static weak var shared: AppModel?

    private var isRestoring: Bool = true
    private var lastLocalHistorySaveTime: Date = .distantPast
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored let isPersistenceEnabled: Bool
    @ObservationIgnored private nonisolated(unsafe) var appearanceObserver: NSObjectProtocol?

    var connections: [SSHConnection]
    var sidebarSelection: SidebarItem? {
        didSet {
            guard !isRestoring, sidebarSelection != oldValue else { return }
            persistTabs()
        }
    }
    var searchText: String = ""

    var openTabs: [SessionTab] = []
    var selectedTabID: SessionTab.ID?
    var reconnectRequests: [SSHConnection.ID: UUID] = [:]
    var showingWhatsNew: Bool = false
    var daemonNeedsRestart: Bool = false
    /// External `macssh://connect?...` request awaiting explicit user confirmation.
    var pendingExternalURLConnection: SSHConnection?

    // Local terminal tab pool — lives at app scope so PTYs survive SwiftUI navigation
    var localTabs: [LocalTerminalTab] = []
    var detachedDaemonSessions: [DaemonSessionSummary] = []
    var selectedLocalTabID: UUID? {
        get {
            if case .localTab(let id) = sidebarSelection { return id }
            return nil
        }
        set {
            if let newValue {
                sidebarSelection = .localTab(newValue)
            }
        }
    }

    var activeLocalTab: LocalTerminalTab? {
        guard let id = selectedLocalTabID else { return nil }
        return localTabs.first { $0.id == id }
    }

    var activeRemoteConnection: SSHConnection? {
        guard case .connection(let id) = sidebarSelection else { return nil }
        return connections.first { $0.id == id }
    }

    var activeRemoteTab: SessionTab? {
        guard case .connection(let id) = sidebarSelection else { return nil }
        return openTabs.first { $0.connection.id == id }
    }

    @MainActor
    var resolvedRemoteConnection: SSHConnection? {
        if case .connection(let id) = sidebarSelection,
           let selected = connections.first(where: { $0.id == id }) {
            return selected
        }
        if let activeID = selectedTab?.connection.id,
           let active = connections.first(where: { $0.id == activeID }) {
            return active
        }
        return connections.first
    }

    // Snippets
    var snippets: [Snippet] = []

    var filteredConnections: [SSHConnection] {
        if searchText.isEmpty {
            return connections
        }
        return connections.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.host.localizedCaseInsensitiveContains(searchText) ||
            $0.username.localizedCaseInsensitiveContains(searchText)
        }
    }

    func upsertSnippet(_ snippet: Snippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[index] = snippet
        } else {
            snippets.append(snippet)
        }
        if isPersistenceEnabled {
            SnippetStore.save(snippets)
        }
    }

    func removeSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        if isPersistenceEnabled {
            SnippetStore.save(snippets)
        }
    }

    private enum TabKeys {
        static let selectedTabConnection = "selectedTabConnection"
        static let localTabs = "localTabs"
        static let selectedLocalTabID = "selectedLocalTabID"
    }

    init(settings: AppSettings = AppSettings(), restorePersistedState: Bool = true) {
        self.settings = settings
        self.isPersistenceEnabled = restorePersistedState
        isRestoring = true
        guard restorePersistedState else {
            connections = []
            snippets = []
            var config = GhosttySurfaceConfiguration()
            config.fontSize = Float(settings.fontSize)
            config.environmentVariables = LocalShellEnvironment.make()
            config.workingDirectory = NSHomeDirectory()
            let surface = GhosttySurfaceView(config: config)
            let localTab = LocalTerminalTab(
                id: UUID(),
                name: "Terminal 1",
                surfaceView: surface,
                isDaemonBacked: false,
                settings: settings
            )
            localTabs = [localTab]
            sidebarSelection = .localTab(localTab.id)
            isRestoring = false
            return
        }
        let stored = ConnectionsStore.load()
        if stored.isEmpty {
            let seed = SSHConnection(name: "Example", host: "example.com", port: 22, username: "root")
            connections = [seed]
        } else {
            connections = stored
        }
        sidebarSelection = nil
        snippets = SnippetStore.load()
        Self.shared = self
        restoreTabs()
        restoreLocalTabs(settings: settings)
        if localTabs.isEmpty {
            var config = GhosttySurfaceConfiguration()
            config.fontSize = Float(settings.fontSize)
            config.environmentVariables = LocalShellEnvironment.make()
            config.workingDirectory = NSHomeDirectory()
            addLocalTab(config: config)
        }
        isRestoring = false

        Task { [weak self] in
            await self?.refreshDaemonSessions()
        }

        appearanceObserver = NotificationCenter.default.addObserver(
            forName: .terminalAppearanceDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyTerminalSettingsToAllSurfaces(settings: self.settings)
            }
        }
    }

    deinit {
        if let observer = appearanceObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var selectedConnection: SSHConnection? {
        guard case .connection(let id) = sidebarSelection else { return nil }
        return connections.first { $0.id == id }
    }

    var selectedTab: SessionTab? {
        guard let selectedTabID else { return openTabs.first }
        return openTabs.first { $0.id == selectedTabID }
    }

    func upsertConnection(_ connection: SSHConnection) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        // Keep any open or cached tab synchronized with the edited host/credentials/theme.
        if let openTab = openTabs.first(where: { $0.connection.id == connection.id }) {
            openTab.updateConnection(connection)
            applyThemeToTab(openTab)
        }
        if let cachedTab = transientTabs[connection.id] {
            cachedTab.updateConnection(connection)
            applyThemeToTab(cachedTab)
        }
        sidebarSelection = .connection(connection.id)
        persist()
    }

    private func applyThemeToTab(_ tab: SessionTab) {
        if let surface = tab.cachedSurface {
            GhosttyTerminalView.applyTerminalConfig(
                to: surface,
                fontName: settings.fontName,
                fontSize: settings.fontSize,
                theme: settings.theme,
                vibrancyEnabled: settings.vibrancyEnabled,
                connectionTheme: tab.connection.themeName,
                appSettings: settings
            )
        }
        if let split = tab.splitSurface {
            GhosttyTerminalView.applyTerminalConfig(
                to: split,
                fontName: settings.fontName,
                fontSize: settings.fontSize,
                theme: settings.theme,
                vibrancyEnabled: settings.vibrancyEnabled,
                connectionTheme: tab.connection.themeName,
                appSettings: settings
            )
        }
    }

    func removeConnection(id: SSHConnection.ID) {
        if let openTab = openTabs.first(where: { $0.connection.id == id }) {
            openTab.terminalModel.disconnect()
            openTab.cachedSurface?.tearDown()
            openTab.cachedSurface = nil
            openTab.closeSplit()
        }
        if let transientTab = transientTabs.removeValue(forKey: id) {
            transientTab.terminalModel.disconnect()
            transientTab.cachedSurface?.tearDown()
            transientTab.cachedSurface = nil
            transientTab.closeSplit()
        }
        if isPersistenceEnabled {
            KeychainStore.deletePassword(account: id.uuidString)
        }

        connections.removeAll { $0.id == id }
        openTabs.removeAll { $0.connection.id == id }
        if case .connection(let selectedID) = sidebarSelection, selectedID == id {
            if let first = connections.first {
                sidebarSelection = .connection(first.id)
            } else if let firstLocal = localTabs.first {
                sidebarSelection = .localTab(firstLocal.id)
            } else {
                sidebarSelection = nil
            }
        }
        if !openTabs.contains(where: { $0.id == selectedTabID }) {
            selectedTabID = openTabs.first?.id
        }
        persist()
    }

    @ObservationIgnored private var transientTabs: [SSHConnection.ID: SessionTab] = [:]

    @MainActor
    func tabForConnection(_ connection: SSHConnection) -> SessionTab {
        if let open = openTabs.first(where: { $0.connection.id == connection.id }) {
            return open
        }
        if let existing = transientTabs[connection.id] {
            return existing
        }
        let tab = SessionTab(connection: connection, settings: settings)
        transientTabs[connection.id] = tab
        return tab
    }

    @MainActor
    func sessionTab(withID id: SessionTab.ID) -> SessionTab? {
        if let open = openTabs.first(where: { $0.id == id }) {
            return open
        }
        return transientTabs.values.first(where: { $0.id == id })
    }

    @MainActor
    func openConnection(_ connection: SSHConnection, autoConnect: Bool = false) {
        let tab: SessionTab
        if let existing = openTabs.first(where: { $0.connection.id == connection.id }) {
            tab = existing
        } else {
            tab = tabForConnection(connection)
            transientTabs.removeValue(forKey: connection.id)
            tab.isProcessExited = false
            tab.connectedAt = Date()
            if !openTabs.contains(where: { $0.id == tab.id }) {
                openTabs.append(tab)
            }
        }
        selectedTabID = tab.id
        sidebarSelection = .connection(connection.id)
        persistTabs()

        if autoConnect {
            if !tab.isTerminalActive {
                tab.cachedSurface?.tearDown()
                tab.cachedSurface = nil
                tab.isProcessExited = false
                tab.connectedAt = Date()
            }
            tab.terminalModel.appModel = self
            tab.terminalModel.connect()
        }
    }

    /// Currently pending SSH tab waiting for user confirmation before disconnecting.
    var pendingDisconnectTab: SessionTab?
    /// Whether confirming `pendingDisconnectTab` should close the tab or only disconnect it.
    var pendingDisconnectClosesTab: Bool = true

    /// Requests closing an open SSH tab.
    func requestCloseTab(_ tabID: SessionTab.ID, settings: AppSettings) {
        guard let tab = openTabs.first(where: { $0.id == tabID }) else { return }
        let isActive = tab.isTerminalActive || tab.terminalModel.status == .connected || tab.terminalModel.status == .connecting
        if settings.confirmBeforeDisconnect, isActive {
            pendingDisconnectClosesTab = true
            pendingDisconnectTab = tab
        } else {
            closeTab(tabID)
        }
    }

    /// Requests disconnecting an SSH tab (keeping the tab open or resetting its surface).
    func requestDisconnectTab(_ tab: SessionTab, settings: AppSettings) {
        let isActive = tab.isTerminalActive || tab.terminalModel.status == .connected || tab.terminalModel.status == .connecting
        if settings.confirmBeforeDisconnect, isActive {
            pendingDisconnectClosesTab = false
            pendingDisconnectTab = tab
        } else {
            disconnectTab(tab)
        }
    }

    func disconnectTab(_ tab: SessionTab) {
        tab.terminalModel.disconnect()
        tab.cachedSurface?.tearDown()
        tab.cachedSurface = nil
        tab.isProcessExited = true
        tab.closeSplit()
    }

    /// Confirms closing or disconnecting the pending tab that was awaiting user confirmation.
    func confirmClosePendingTab() {
        if let tab = pendingDisconnectTab {
            if pendingDisconnectClosesTab {
                closeTab(tab.id)
            } else {
                disconnectTab(tab)
            }
            pendingDisconnectTab = nil
        }
    }

    /// Reconnects the currently viewed remote SSH session (both SSH2Kit monitor/SFTP and interactive Ghostty PTY).
    func reconnectActiveRemoteSession() {
        guard let conn = activeRemoteConnection else { return }
        let tab = tabForConnection(conn)
        if !openTabs.contains(where: { $0.id == tab.id }) {
            openTabs.append(tab)
        }
        selectedTabID = tab.id
        tab.terminalModel.appModel = self
        tab.terminalModel.reconnect()
        requestReconnect(connectionID: conn.id)
    }

    func closeTab(_ tabID: SessionTab.ID) {
        if let tab = openTabs.first(where: { $0.id == tabID }) {
            tab.terminalModel.disconnect()
            tab.cachedSurface?.tearDown()
            tab.cachedSurface = nil
            tab.closeSplit()
            transientTabs.removeValue(forKey: tab.connection.id)
        }
        openTabs.removeAll { $0.id == tabID }
        if selectedTabID == tabID {
            selectedTabID = openTabs.last?.id
            if let lastTabConnectionID = openTabs.last?.connection.id {
                sidebarSelection = .connection(lastTabConnectionID)
            } else if let lastLocalTab = localTabs.last {
                sidebarSelection = .localTab(lastLocalTab.id)
            }
        }
        persistTabs()
    }

    // MARK: - Terminal Appearance Management

    /// Applies font-family, font-size, theme and vibrancy to all active surfaces (SSH and Local, including splits).
    @MainActor
    func applyTerminalSettingsToAllSurfaces(settings: AppSettings) {
        for tab in openTabs {
            let connTheme = tab.connection.themeName
            if let surface = tab.cachedSurface {
                GhosttyTerminalView.applyTerminalConfig(
                    to: surface,
                    fontName: settings.fontName,
                    fontSize: settings.fontSize,
                    theme: settings.theme,
                    vibrancyEnabled: settings.vibrancyEnabled,
                    connectionTheme: connTheme,
                    appSettings: settings
                )
            }
            if let split = tab.splitSurface {
                GhosttyTerminalView.applyTerminalConfig(
                    to: split,
                    fontName: settings.fontName,
                    fontSize: settings.fontSize,
                    theme: settings.theme,
                    vibrancyEnabled: settings.vibrancyEnabled,
                    connectionTheme: connTheme,
                    appSettings: settings
                )
            }
        }
        for tab in localTabs {
            GhosttyTerminalView.applyTerminalConfig(
                to: tab.surfaceView,
                fontName: settings.fontName,
                fontSize: settings.fontSize,
                theme: settings.theme,
                vibrancyEnabled: settings.vibrancyEnabled,
                appSettings: settings
            )
            if let split = tab.splitSurface {
                GhosttyTerminalView.applyTerminalConfig(
                    to: split,
                    fontName: settings.fontName,
                    fontSize: settings.fontSize,
                    theme: settings.theme,
                    vibrancyEnabled: settings.vibrancyEnabled,
                    appSettings: settings
                )
            }
        }
    }

    // MARK: - Local Terminal Tab Management

    /// Creates a new local terminal tab with a pre-built surface and returns it.
    @MainActor
    func addLocalTab(config: GhosttySurfaceConfiguration) {
        let nextNumber = nextAvailableLocalTabNumber()
        let tabID = UUID()
        let title = "Terminal \(nextNumber)"
        let built = LocalTerminalTab.makeSurfaceConfig(
            sessionKey: tabID.uuidString,
            title: title,
            workingDirectory: config.workingDirectory,
            fallbackCommand: config.command,
            settings: settings
        )
        var effectiveConfig = built.config
        effectiveConfig.fontSize = config.fontSize
        if !config.environmentVariables.isEmpty {
            effectiveConfig.environmentVariables = config.environmentVariables
        }
        let surface = GhosttySurfaceView(config: effectiveConfig)
        let tab = LocalTerminalTab(
            id: tabID,
            name: title,
            surfaceView: surface,
            isDaemonBacked: built.isDaemonBacked,
            initialWorkingDirectory: effectiveConfig.workingDirectory,
            settings: settings
        )
        localTabs.append(tab)
        sidebarSelection = .localTab(tab.id)
        persistTabs()
    }

    /// Finds the smallest positive integer not already used by an existing local tab name.
    private func nextAvailableLocalTabNumber() -> Int {
        let usedNumbers = Set(localTabs.compactMap { tab -> Int? in
            // Match "Terminal N" pattern
            let prefix = "Terminal "
            guard tab.name.hasPrefix(prefix) else { return nil }
            return Int(tab.name.dropFirst(prefix.count))
        })
        var n = 1
        while usedNumbers.contains(n) { n += 1 }
        return n
    }

    @MainActor
    func checkDaemonStatusOnLaunch() async {
        let status = await DaemonClient.shared.status()
        daemonNeedsRestart = (status?.isBinaryMismatched == true)
        if status?.isBinaryMismatched == true {
            ToastManager.shared.show(
                String(localized: "Background terminal daemon (macsshd) is outdated"),
                message: String(localized: "Restart macsshd in Settings → Terminal to apply updates and permissions."),
                preset: .warning,
                duration: 6.0
            )
        }
    }

    @MainActor
    func restartDaemon(settings: AppSettings) async -> Result<DaemonStatus, Error> {
        saveLocalSessionsHistory(settings: settings, force: true)
        do {
            let status = try await DaemonClient.shared.restartDaemon()
            daemonNeedsRestart = status.isBinaryMismatched
            for tab in localTabs where tab.isDaemonBacked {
                if tab.isSplit && tab.isSplitDaemonBacked {
                    tab.closeSplit(killDaemonSession: false)
                }
                tab.restart(restoreHistory: true)
            }
            await refreshDaemonSessions()
            return .success(status)
        } catch {
            return .failure(error)
        }
    }

    /// Refreshes the list of background `macsshd` sessions that are not currently attached to an open tab.
    @MainActor
    func refreshDaemonSessions() async {
        guard isPersistenceEnabled else { return }
        let allSessions = await DaemonClient.shared.listSessions(autostart: false)
        var openKeys = Set<String>()
        for tab in localTabs {
            openKeys.insert(tab.daemonSessionKey)
            if let splitKey = tab.splitSessionKey {
                openKeys.insert(splitKey)
            }
        }
        self.detachedDaemonSessions = allSessions.filter { !openKeys.contains($0.sessionKey) }
    }

    /// Detaches a local terminal tab to `macsshd` background without terminating its shell process.
    @MainActor
    func detachLocalTab(_ id: UUID) {
        guard let index = localTabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = localTabs[index]
        guard tab.isDaemonBacked else {
            ToastManager.shared.show(
                String(localized: "Enable 'Keep Local Sessions Alive' in Settings to detach new tabs."),
                preset: .warning
            )
            return
        }
        let wasSplit = tab.isSplit
        let wasSplitDaemon = tab.isSplitDaemonBacked
        let splitKey = tab.splitSessionKey
        if wasSplit {
            tab.closeSplit(killDaemonSession: false)
        }
        let wasSelected = (selectedLocalTabID == id)
        localTabs.remove(at: index)
        tab.surfaceView.tearDown()
        if wasSelected {
            if !localTabs.isEmpty {
                let nextIndex = min(index, localTabs.count - 1)
                sidebarSelection = .localTab(localTabs[nextIndex].id)
            } else {
                sidebarSelection = nil
            }
        }
        persistTabs()
        ToastManager.shared.show(String(localized: "Session moved to background"), preset: .info)

        let sessionKey = tab.daemonSessionKey
        Task { [weak self] in
            await DaemonClient.shared.detachSession(target: sessionKey)
            if wasSplit && wasSplitDaemon, let splitKey {
                await DaemonClient.shared.detachSession(target: splitKey)
            }
            await self?.refreshDaemonSessions()
        }
    }

    /// Reattaches a detached background `macsshd` session as a local terminal tab.
    @MainActor
    func reattachDaemonSession(_ summary: DaemonSessionSummary, settings: AppSettings? = nil) {
        let resolvedSettings = settings ?? self.settings
        if let existing = localTabs.first(where: { $0.daemonSessionKey == summary.sessionKey || $0.id.uuidString == summary.sessionKey }) {
            sidebarSelection = .localTab(existing.id)
            return
        }
        let tabID = UUID(uuidString: summary.sessionKey) ?? UUID()
        let resolvedTitle = summary.attributes["title"] ?? summary.title
        var config = GhosttySurfaceConfiguration()
        config.fontSize = Float(resolvedSettings.fontSize)
        config.environmentVariables = LocalShellEnvironment.make()
        let resolvedCwd = summary.currentDirectory ?? NSHomeDirectory()
        config.workingDirectory = resolvedCwd
        // Always attach via bridge when explicitly reattaching a macsshd session.
        let bridge = DaemonClient.bridgeCommand(
            sessionKey: summary.sessionKey,
            title: resolvedTitle,
            workingDirectory: resolvedCwd
        )
        config.command = bridge
        let surface = GhosttySurfaceView(config: config)
        let restoredTab = LocalTerminalTab(
            id: tabID,
            daemonSessionKey: summary.sessionKey,
            name: resolvedTitle,
            surfaceView: surface,
            isDaemonBacked: bridge != nil,
            settings: resolvedSettings
        )
        restoredTab.currentDirectoryPath = resolvedCwd
        localTabs.append(restoredTab)
        sidebarSelection = .localTab(restoredTab.id)
        detachedDaemonSessions.removeAll { $0.sessionKey == summary.sessionKey }
        persistTabs()
        Task { [weak self] in
            await self?.refreshDaemonSessions()
        }
    }

    /// Terminates a detached background `macsshd` session.
    @MainActor
    func killDetachedDaemonSession(_ sessionKey: String) {
        detachedDaemonSessions.removeAll { $0.sessionKey == sessionKey }
        Task { [weak self] in
            await DaemonClient.shared.closeSession(target: sessionKey)
            await self?.refreshDaemonSessions()
        }
    }

    /// Removes a local terminal tab by ID and terminates its backing `macsshd` session.
    func removeLocalTab(_ id: UUID) {
        guard let index = localTabs.firstIndex(where: { $0.id == id }) else { return }
        let removedTab = localTabs[index]
        let sessionKey = removedTab.daemonSessionKey
        let splitKey = removedTab.splitSessionKey
        SessionHistoryStore.shared.remove(tabID: id)
        let wasSelected = (selectedLocalTabID == id)
        localTabs.remove(at: index)
        removedTab.closeSplit(killDaemonSession: false)
        removedTab.surfaceView.tearDown()
        if wasSelected {
            if !localTabs.isEmpty {
                let nextIndex = min(index, localTabs.count - 1)
                sidebarSelection = .localTab(localTabs[nextIndex].id)
            } else if let firstConn = connections.first {
                sidebarSelection = .connection(firstConn.id)
            } else {
                sidebarSelection = nil
            }
        }
        persistTabs()
        Task { [weak self] in
            await DaemonClient.shared.closeSession(target: sessionKey)
            if let splitKey {
                await DaemonClient.shared.closeSession(target: splitKey)
            }
            await self?.refreshDaemonSessions()
        }
    }

    /// Closes all local tabs except the specified one.
    func closeOtherLocalTabs(_ keepID: UUID) {
        guard localTabs.contains(where: { $0.id == keepID }) else { return }
        let removedTabs = localTabs.filter { $0.id != keepID }
        let removedKeys = removedTabs.map { (sessionKey: $0.daemonSessionKey, splitKey: $0.splitSessionKey) }
        for tab in removedTabs {
            SessionHistoryStore.shared.remove(tabID: tab.id)
            tab.closeSplit(killDaemonSession: false)
            tab.surfaceView.tearDown()
        }
        localTabs.removeAll { $0.id != keepID }
        sidebarSelection = .localTab(keepID)
        persistTabs()
        Task { [weak self] in
            for keys in removedKeys {
                await DaemonClient.shared.closeSession(target: keys.sessionKey)
                if let splitKey = keys.splitKey {
                    await DaemonClient.shared.closeSession(target: splitKey)
                }
            }
            await self?.refreshDaemonSessions()
        }
    }

    /// Closes all local tabs positioned below the specified one.
    func closeLocalTabsBelow(_ id: UUID) {
        guard let index = localTabs.firstIndex(where: { $0.id == id }) else { return }
        let removedTabs = Array(localTabs.suffix(from: index + 1))
        let removedKeys = removedTabs.map { (sessionKey: $0.daemonSessionKey, splitKey: $0.splitSessionKey) }
        for tab in removedTabs {
            SessionHistoryStore.shared.remove(tabID: tab.id)
            tab.closeSplit(killDaemonSession: false)
            tab.surfaceView.tearDown()
        }
        localTabs = Array(localTabs.prefix(index + 1))
        if let currentSelected = selectedLocalTabID, !localTabs.contains(where: { $0.id == currentSelected }) {
            sidebarSelection = .localTab(id)
        }
        persistTabs()
        Task { [weak self] in
            for keys in removedKeys {
                await DaemonClient.shared.closeSession(target: keys.sessionKey)
                if let splitKey = keys.splitKey {
                    await DaemonClient.shared.closeSession(target: splitKey)
                }
            }
            await self?.refreshDaemonSessions()
        }
    }

    /// Moves the specified local tab up by one position.
    func moveLocalTabUp(_ id: UUID) {
        guard let index = localTabs.firstIndex(where: { $0.id == id }), index > 0 else { return }
        localTabs.swapAt(index, index - 1)
        persistTabs()
    }

    /// Moves the specified local tab down by one position.
    func moveLocalTabDown(_ id: UUID) {
        guard let index = localTabs.firstIndex(where: { $0.id == id }), index < localTabs.count - 1 else { return }
        localTabs.swapAt(index, index + 1)
        persistTabs()
    }

    /// Moves a local tab from one position to another (for drag-and-drop reordering).
    func moveLocalTab(fromID: UUID, toID: UUID) {
        guard fromID != toID,
              let fromIndex = localTabs.firstIndex(where: { $0.id == fromID }),
              let toIndex = localTabs.firstIndex(where: { $0.id == toID }) else { return }
        let tab = localTabs.remove(at: fromIndex)
        localTabs.insert(tab, at: toIndex)
        persistTabs()
    }

    /// Clears the active terminal view's screen and scrollback buffer, and removes persistent history.
    func clearCurrentTerminal() {
        if sidebarSelection?.isLocalTerminal == true,
           let id = selectedLocalTabID,
           let tab = localTabs.first(where: { $0.id == id }) {
            tab.surfaceView.clearScreen()
            tab.splitSurface?.clearScreen()
            SessionHistoryStore.shared.remove(tabID: tab.id)
        } else if let tab = activeRemoteTab {
            tab.cachedSurface?.clearScreen()
            tab.splitSurface?.clearScreen()
        }
    }

    /// Moves an open SSH tab from one position to another (for drag-and-drop reordering).
    func moveOpenTab(fromID: UUID, toID: UUID) {
        guard fromID != toID,
              let fromIndex = openTabs.firstIndex(where: { $0.id == fromID }),
              let toIndex = openTabs.firstIndex(where: { $0.id == toID }) else { return }
        let tab = openTabs.remove(at: fromIndex)
        openTabs.insert(tab, at: toIndex)
        persistTabs()
    }

    /// Duplicates a local tab with a fresh surface.
    @MainActor
    func duplicateLocalTab(_ id: UUID, settings: AppSettings) {
        guard let sourceTab = localTabs.first(where: { $0.id == id }) else { return }
        let newID = UUID()
        let newName = "\(sourceTab.name) (Copy)"
        let built = LocalTerminalTab.makeSurfaceConfig(
            sessionKey: newID.uuidString,
            title: newName,
            workingDirectory: sourceTab.currentDirectoryPath ?? NSHomeDirectory(),
            settings: settings
        )

        let surface = GhosttySurfaceView(config: built.config)
        let newTab = LocalTerminalTab(
            id: newID,
            name: newName,
            surfaceView: surface,
            isDaemonBacked: built.isDaemonBacked,
            settings: settings
        )
        newTab.hasCustomUserTitle = sourceTab.hasCustomUserTitle
        if let index = localTabs.firstIndex(where: { $0.id == id }) {
            localTabs.insert(newTab, at: index + 1)
        } else {
            localTabs.append(newTab)
        }
        sidebarSelection = .localTab(newTab.id)
        persistTabs()
    }

    @MainActor
    func requestReconnect(connectionID: SSHConnection.ID) {
        // Clear the cached surface so the next makeNSView call starts a fresh PTY.
        if let tab = openTabs.first(where: { $0.connection.id == connectionID }) {
            tab.cachedSurface?.onEvent = nil
            tab.cachedSurface?.tearDown()
            tab.cachedSurface = nil
            tab.closeSplit()
            tab.isProcessExited = false
            tab.connectedAt = Date()
        }
        reconnectRequests[connectionID] = UUID()
    }

    func nextTab() {
        if case .localTab(let currentID) = sidebarSelection {
            guard !localTabs.isEmpty else { return }
            guard let index = localTabs.firstIndex(where: { $0.id == currentID }) else {
                if let first = localTabs.first {
                    sidebarSelection = .localTab(first.id)
                }
                return
            }
            let nextIndex = (index + 1) % localTabs.count
            sidebarSelection = .localTab(localTabs[nextIndex].id)
        } else {
            guard !openTabs.isEmpty else { return }
            guard let currentID = selectedTabID,
                  let index = openTabs.firstIndex(where: { $0.id == currentID }) else {
                selectedTabID = openTabs.first?.id
                if let firstID = openTabs.first?.connection.id {
                    sidebarSelection = .connection(firstID)
                }
                return
            }
            let nextIndex = (index + 1) % openTabs.count
            selectedTabID = openTabs[nextIndex].id
            sidebarSelection = .connection(openTabs[nextIndex].connection.id)
        }
    }

    func previousTab() {
        if case .localTab(let currentID) = sidebarSelection {
            guard !localTabs.isEmpty else { return }
            guard let index = localTabs.firstIndex(where: { $0.id == currentID }) else {
                if let first = localTabs.first {
                    sidebarSelection = .localTab(first.id)
                }
                return
            }
            let nextIndex = (index - 1 + localTabs.count) % localTabs.count
            sidebarSelection = .localTab(localTabs[nextIndex].id)
        } else {
            guard !openTabs.isEmpty else { return }
            guard let currentID = selectedTabID,
                  let index = openTabs.firstIndex(where: { $0.id == currentID }) else {
                selectedTabID = openTabs.last?.id
                if let lastID = openTabs.last?.connection.id {
                    sidebarSelection = .connection(lastID)
                }
                return
            }
            let nextIndex = (index - 1 + openTabs.count) % openTabs.count
            selectedTabID = openTabs[nextIndex].id
            sidebarSelection = .connection(openTabs[nextIndex].connection.id)
        }
    }

    func selectTab(at index: Int) {
        if case .localTab = sidebarSelection {
            guard index >= 0 && index < localTabs.count else { return }
            sidebarSelection = .localTab(localTabs[index].id)
        } else {
            guard index >= 0 && index < openTabs.count else { return }
            selectedTabID = openTabs[index].id
            sidebarSelection = .connection(openTabs[index].connection.id)
        }
    }

    struct DataImportSummary: Equatable, Sendable {
        let connectionCount: Int
        let snippetCount: Int?
        let isLegacyConnectionsOnly: Bool
    }

    func makeDataBundle() -> MacSSHDataBundle {
        MacSSHDataBundle(connections: connections, snippets: snippets)
    }

    @discardableResult
    func exportDataBundle(to url: URL) -> Bool {
        DataBundleCodec.export(makeDataBundle(), to: url)
    }

    @discardableResult
    func importDataBundle(from url: URL, mode: ImportMode) -> DataImportSummary? {
        guard let imported = DataBundleCodec.import(from: url) else { return nil }
        return applyImportedBundle(imported, mode: mode)
    }

    @discardableResult
    func importDataBundle(_ data: Data, mode: ImportMode) throws -> DataImportSummary {
        let imported = try DataBundleCodec.decode(data)
        return applyImportedBundle(imported, mode: mode)
    }

    @discardableResult
    func exportConnections(to url: URL) -> Bool {
        exportDataBundle(to: url)
    }

    @discardableResult
    func importConnections(from url: URL, mode: ImportMode) -> Bool {
        importDataBundle(from: url, mode: mode) != nil
    }

    func importConnectionsData(_ data: Data, mode: ImportMode) throws {
        _ = try importDataBundle(data, mode: mode)
    }

    static func validatedImportedConnections(_ imported: [SSHConnection]) -> [SSHConnection] {
        imported.filter { connection in
            isValidHost(connection.host) &&
            isValidUsername(connection.username) &&
            (1...65535).contains(connection.port)
        }
    }

    static func validatedImportedSnippets(_ imported: [Snippet]) -> [Snippet] {
        imported.filter { snippet in
            !snippet.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !snippet.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func applyImportedBundle(_ imported: DecodedDataBundle, mode: ImportMode) -> DataImportSummary {
        let validConnections = Self.validatedImportedConnections(imported.connections)
        applyImportedConnections(validConnections, mode: mode)

        var validSnippetCount: Int?
        if let incomingSnippets = imported.snippets {
            let validSnippets = Self.validatedImportedSnippets(incomingSnippets)
            validSnippetCount = validSnippets.count
            switch mode {
            case .merge:
                snippets = Self.mergeSnippets(existing: snippets, incoming: validSnippets)
            case .replace:
                snippets = validSnippets
            }
            if isPersistenceEnabled {
                SnippetStore.save(snippets)
            }
        }

        return DataImportSummary(
            connectionCount: validConnections.count,
            snippetCount: validSnippetCount,
            isLegacyConnectionsOnly: imported.isLegacyConnectionsOnly
        )
    }

    private func applyImportedConnections(_ validImported: [SSHConnection], mode: ImportMode) {
        switch mode {
        case .merge:
            connections = Self.mergeConnections(existing: connections, incoming: validImported)
        case .replace:
            let keptIDs = Set(validImported.map(\.id))
            for oldConnection in connections where !keptIDs.contains(oldConnection.id) {
                KeychainStore.deletePassword(account: oldConnection.id.uuidString)
            }
            for tab in openTabs {
                tab.terminalModel.disconnect()
                tab.cachedSurface?.onEvent = nil
                tab.cachedSurface?.tearDown()
                tab.cachedSurface = nil
                tab.closeSplit()
            }
            for tab in transientTabs.values {
                tab.terminalModel.disconnect()
                tab.cachedSurface?.onEvent = nil
                tab.cachedSurface?.tearDown()
                tab.cachedSurface = nil
                tab.closeSplit()
            }
            openTabs.removeAll()
            transientTabs.removeAll()
            selectedTabID = nil
            connections = validImported
        }
        if let first = connections.first {
            sidebarSelection = .connection(first.id)
        } else if case .connection = sidebarSelection {
            sidebarSelection = localTabs.first.map { .localTab($0.id) }
        }
        persist()
    }

    static func mergeConnections(existing: [SSHConnection], incoming: [SSHConnection]) -> [SSHConnection] {
        var result = existing
        var usedIDs = Set(existing.map(\.id))
        for item in incoming {
            let lowerHost = item.host.lowercased()
            if result.contains(where: { $0.host.lowercased() == lowerHost && $0.port == item.port && $0.username == item.username }) {
                continue
            }
            var sanitized = item
            if usedIDs.contains(sanitized.id) {
                sanitized = SSHConnection(
                    id: UUID(),
                    name: sanitized.name,
                    host: sanitized.host,
                    port: sanitized.port,
                    username: sanitized.username,
                    keyPath: sanitized.keyPath,
                    usePublicKey: sanitized.usePublicKey,
                    history: sanitized.history,
                    themeName: sanitized.themeName
                )
            }
            usedIDs.insert(sanitized.id)
            result.append(sanitized)
        }
        return result
    }

    static func mergeSnippets(existing: [Snippet], incoming: [Snippet]) -> [Snippet] {
        var result = existing
        var usedIDs = Set(existing.map(\.id))
        for item in incoming {
            let normalizedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normalizedCommand = item.command.trimmingCharacters(in: .whitespacesAndNewlines)
            let isDuplicate = result.contains { current in
                current.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedTitle &&
                current.command.trimmingCharacters(in: .whitespacesAndNewlines) == normalizedCommand
            }
            if isDuplicate {
                continue
            }
            var sanitized = item
            if usedIDs.contains(sanitized.id) {
                sanitized = Snippet(
                    id: UUID(),
                    title: sanitized.title,
                    command: sanitized.command,
                    autoExecute: sanitized.autoExecute,
                    category: sanitized.category,
                    createdAt: sanitized.createdAt
                )
            }
            usedIDs.insert(sanitized.id)
            result.append(sanitized)
        }
        return result
    }

    func recordHistory(for connectionID: SSHConnection.ID, isSuccess: Bool) {
        guard let index = connections.firstIndex(where: { $0.id == connectionID }) else { return }
        connections[index].appendHistory(isSuccess: isSuccess)
        NotificationService.shared.notifyConnection(success: isSuccess, name: connections[index].name)
        
        // Also update any active tabs holding this connection
        for i in 0..<openTabs.count {
            if openTabs[i].connection.id == connectionID {
                openTabs[i].connection = connections[index]
            }
        }
        
        persist()
    }

    private func persist() {
        guard isPersistenceEnabled else { return }
        ConnectionsStore.save(connections)
        persistTabs()
    }

    func persistTabs() {
        guard isPersistenceEnabled else { return }
        let defaults = UserDefaults.standard
        if let selected = selectedTab?.connection.id {
            defaults.set(selected.uuidString, forKey: TabKeys.selectedTabConnection)
        } else {
            defaults.removeObject(forKey: TabKeys.selectedTabConnection)
        }

        let localTabsData = localTabs.map { tab -> [String: String] in
            return [
                "id": tab.id.uuidString,
                "daemonSessionKey": tab.daemonSessionKey,
                "name": tab.name,
                "hasCustomUserTitle": tab.hasCustomUserTitle ? "1" : "0"
            ]
        }
        defaults.set(localTabsData, forKey: TabKeys.localTabs)
        defaults.set(selectedLocalTabID?.uuidString, forKey: TabKeys.selectedLocalTabID)
        // NOTE: history persistence is intentionally NOT done here — persistTabs
        // fires on every sidebar selection change; scrollback is saved on app
        // resign/terminate instead (see MacSSHApp notification wiring).
    }

    // MARK: - Local Terminal Session History

    /// Saves the scrollback history for all active local terminal tabs.
    @MainActor
    func saveLocalSessionsHistory(settings: AppSettings = AppSettings(), force: Bool = false) {
        guard isPersistenceEnabled else { return }
        guard !isRestoring else { return }
        guard settings.restoreLocalTerminalHistory else { return }
        guard !localTabs.isEmpty else { return }
        if !force {
            let now = Date()
            guard now.timeIntervalSince(lastLocalHistorySaveTime) >= 3.0 else { return }
            lastLocalHistorySaveTime = now
        }
        let store = SessionHistoryStore.shared
        if force {
            store.flushPendingSaves()
        }

        let now = Date()
        for tab in localTabs {
            let limit = min(max(settings.scrollbackHistoryLimit, 100), 50_000)
            if let text = tab.surfaceView.readFullVTText(maxLines: limit) ?? tab.surfaceView.readFullText(maxLines: limit) {
                if !force {
                    store.saveSnapshotAsync(
                        tabID: tab.id,
                        rawText: text,
                        tabName: tab.name,
                        quittedAt: now,
                        connectedAt: tab.connectedAt
                    )
                    continue
                }

                let cleaned = SessionHistoryStore.sanitizeHistoryText(text)
                let nonEmptyCount = SessionHistoryFormatter.nonEmptyLineCount(in: cleaned)

                // Avoid erasing persisted history if save fires right after launch before the PTY renders.
                if nonEmptyCount == 0 && now.timeIntervalSince(tab.connectedAt) < 2.0 {
                    continue
                }

                guard nonEmptyCount >= SessionHistoryFormatter.minimumNonEmptyLineCount else {
                    store.remove(tabID: tab.id)
                    continue
                }

                let metadata = SessionHistoryStore.Metadata(
                    quittedAt: now,
                    tabName: tab.name
                )
                store.save(tabID: tab.id, text: cleaned, metadata: metadata)
            }
        }
    }

    @MainActor
    private func restoreTabs() {
        let defaults = UserDefaults.standard
        openTabs = []
        selectedTabID = nil

        let connectionsByID = Dictionary(
            connections.map { ($0.id.uuidString, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        if let selectedID = defaults.string(forKey: TabKeys.selectedTabConnection),
           let uuid = UUID(uuidString: selectedID),
           connectionsByID[selectedID] != nil {
            sidebarSelection = .connection(uuid)
        } else if let selectedLocalIDStr = defaults.string(forKey: TabKeys.selectedLocalTabID),
                  let localUUID = UUID(uuidString: selectedLocalIDStr) {
            sidebarSelection = .localTab(localUUID)
        } else {
            if let firstID = connections.first?.id {
                sidebarSelection = .connection(firstID)
            } else {
                sidebarSelection = nil
            }
        }
    }

    @MainActor
    func restoreLocalTabs(settings: AppSettings) {
        guard isPersistenceEnabled else { return }
        let defaults = UserDefaults.standard
        defer { reconcileRestoredSelection(defaults: defaults) }

        guard let savedTabs = defaults.array(forKey: TabKeys.localTabs) as? [[String: String]],
              !savedTabs.isEmpty else {
            return
        }
        
        for tabDict in savedTabs {
            guard let idString = tabDict["id"],
                  let uuid = UUID(uuidString: idString),
                  let name = tabDict["name"] else {
                continue
            }

            if localTabs.contains(where: { $0.id == uuid }) {
                continue
            }

            let daemonKey = tabDict["daemonSessionKey"] ?? uuid.uuidString

            let willUseDaemon = settings.keepLocalSessionsAlive
                && DaemonClient.bridgeCommand(
                    sessionKey: daemonKey,
                    title: name,
                    workingDirectory: NSHomeDirectory()
                ) != nil

            var restoreCmd: String? = nil
            var historyTabID: UUID? = nil
            var historyLineLimit: Int? = nil
            if settings.restoreLocalTerminalHistory {
                if willUseDaemon {
                    if SessionHistoryStore.shared.hasHistory(tabID: uuid) {
                        historyTabID = uuid
                        historyLineLimit = settings.scrollbackHistoryLimit
                    }
                } else if let (historyText, meta) = SessionHistoryStore.shared.load(tabID: uuid) {
                    restoreCmd = SessionHistoryStore.prepareHistoryRestoreCommand(
                        tabID: uuid,
                        historyText: historyText,
                        quittedAt: meta.quittedAt,
                        lineLimit: settings.scrollbackHistoryLimit
                    )
                }
            }

            let built = LocalTerminalTab.makeSurfaceConfig(
                sessionKey: daemonKey,
                title: name,
                workingDirectory: NSHomeDirectory(),
                fallbackCommand: restoreCmd,
                historyTabID: historyTabID,
                historyLineLimit: historyLineLimit,
                settings: settings
            )

            let surface = GhosttySurfaceView(config: built.config)
            let restoredTab = LocalTerminalTab(
                id: uuid,
                daemonSessionKey: daemonKey,
                name: name,
                surfaceView: surface,
                isDaemonBacked: built.isDaemonBacked,
                settings: settings
            )
            restoredTab.hasCustomUserTitle = (tabDict["hasCustomUserTitle"] == "1")
            localTabs.append(restoredTab)
        }

        // Remove scrollback files for tabs that no longer exist (privacy + disk).
        SessionHistoryStore.shared.prune(activeTabIDs: Set(localTabs.map { $0.id }))
    }

    @MainActor
    private func reconcileRestoredSelection(defaults: UserDefaults) {
        if let selectedIDString = defaults.string(forKey: TabKeys.selectedLocalTabID),
           let selectedUUID = UUID(uuidString: selectedIDString),
           localTabs.contains(where: { $0.id == selectedUUID }) {
            if case .connection = sidebarSelection {
                // Preserve restored remote selection when selectedTabConnection took priority.
            } else {
                self.selectedLocalTabID = selectedUUID
            }
        } else if case .localTab(let pendingID) = sidebarSelection,
                  !localTabs.contains(where: { $0.id == pendingID }) {
            if let first = localTabs.first {
                self.sidebarSelection = .localTab(first.id)
            } else if let firstConn = connections.first {
                self.sidebarSelection = .connection(firstConn.id)
            } else {
                self.sidebarSelection = nil
            }
        } else if sidebarSelection == nil, let first = localTabs.first {
            self.sidebarSelection = .localTab(first.id)
        }
    }

    static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 255, !host.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn: ".-:[]")
        return host.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || allowed.contains($0)
        }
    }

    static func isValidUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 128, !username.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn: "._-+@")
        return username.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || allowed.contains($0)
        }
    }

    static func parseConnectURL(_ url: URL) -> (host: String, port: Int, username: String?)? {
        guard let scheme = url.scheme?.lowercased(), scheme == "macssh" else { return nil }
        guard url.host == "connect" else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        guard let queryItems = components.queryItems else { return nil }

        var host = ""
        var port = 22
        var explicitUsername: String? = nil

        for item in queryItems {
            if item.name == "host", let val = item.value {
                host = val.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if item.name == "port" {
                guard let val = item.value, let p = Int(val), (1...65535).contains(p) else {
                    return nil
                }
                port = p
            } else if item.name == "user", let val = item.value {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    explicitUsername = trimmed
                }
            }
        }

        guard Self.isValidHost(host) else { return nil }
        if let explicitUsername, !Self.isValidUsername(explicitUsername) { return nil }
        return (host, port, explicitUsername)
    }

    /// Parses `macssh://open-local?path=<encoded>` and returns the raw directory path if well-formed.
    nonisolated static func parseOpenLocalDirectoryURL(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "macssh",
              url.host?.lowercased() == "open-local",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawPath = components.queryItems?.first(where: { $0.name == "path" })?.value else {
            return nil
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        return trimmed
    }

    /// Validates an existing local path and returns a standardized directory path
    /// (falling back to the parent directory when given an existing regular file).
    nonisolated static func resolveExistingDirectoryPath(from rawPath: String) -> String? {
        guard !rawPath.isEmpty, !rawPath.contains("\0") else { return nil }
        let expanded = (rawPath as NSString).expandingTildeInPath
        let standardizedURL = URL(fileURLWithPath: expanded).standardizedFileURL
        let standardizedPath = standardizedURL.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardizedPath, isDirectory: &isDirectory) else {
            return nil
        }
        if isDirectory.boolValue {
            return standardizedPath
        }
        return standardizedURL.deletingLastPathComponent().path
    }

    @MainActor
    @discardableResult
    func openLocalDirectory(_ rawPath: String) -> Bool {
        guard let resolvedPath = Self.resolveExistingDirectoryPath(from: rawPath) else {
            return false
        }
        var config = GhosttySurfaceConfiguration()
        config.workingDirectory = resolvedPath
        config.fontSize = Float(settings.fontSize)
        config.environmentVariables = LocalShellEnvironment.make(
            enableCompletionHook: settings.commandCompletionEnabled && settings.localShellCompletionHookEnabled
        )
        addLocalTab(config: config)
        NSApp.activate(ignoringOtherApps: true)
        if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain }) {
            mainWindow.makeKeyAndOrderFront(nil)
        }
        return true
    }

    @MainActor
    func handleURL(_ url: URL) {
        if url.isFileURL {
            _ = openLocalDirectory(url.path)
            return
        }
        if let localPath = Self.parseOpenLocalDirectoryURL(url) {
            _ = openLocalDirectory(localPath)
            return
        }

        guard let parsed = Self.parseConnectURL(url) else { return }

        // Even when matching an existing saved host (case-sensitive POSIX username), require
        // explicit confirmation so an external macssh:// link never triggers silent SSH login.
        if let existingConnection = connections.first(where: {
            $0.host.lowercased() == parsed.host.lowercased() &&
            $0.port == parsed.port &&
            (parsed.username == nil || $0.username == parsed.username!)
        }) {
            pendingExternalURLConnection = existingConnection
            return
        }

        let resolvedUser = parsed.username ?? "root"
        guard Self.isValidUsername(resolvedUser) else { return }
        pendingExternalURLConnection = SSHConnection(
            name: "\(resolvedUser)@\(parsed.host)",
            host: parsed.host,
            port: parsed.port,
            username: resolvedUser
        )
    }

    @MainActor
    func confirmPendingExternalURLConnection() {
        guard let connection = pendingExternalURLConnection else { return }
        pendingExternalURLConnection = nil
        if !connections.contains(where: { $0.id == connection.id }) {
            connections.append(connection)
            persist()
        }
        openConnection(connection, autoConnect: true)
    }
}
