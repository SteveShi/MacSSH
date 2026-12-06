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
        SnippetStore.save(snippets)
    }

    func removeSnippet(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        SnippetStore.save(snippets)
    }

    private enum TabKeys {
        static let selectedTabConnection = "selectedTabConnection"
        static let localTabs = "localTabs"
        static let selectedLocalTabID = "selectedLocalTabID"
    }

    init(settings: AppSettings = AppSettings()) {
        self.settings = settings
        isRestoring = true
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
        KeychainStore.deletePassword(account: id.uuidString)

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

    func removeSelectedConnection() {
        guard case .connection(let id) = sidebarSelection else { return }
        removeConnection(id: id)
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

    /// Refreshes the list of background `macsshd` sessions that are not currently attached to an open tab.
    @MainActor
    func refreshDaemonSessions() async {
        let allSessions = await DaemonClient.shared.listSessions(autostart: false)
        var openKeys = Set<String>()
        for tab in localTabs {
            openKeys.insert(tab.id.uuidString)
            openKeys.insert(tab.splitSessionKey)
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

        let sessionKey = id.uuidString
        Task { [weak self] in
            await DaemonClient.shared.detachSession(target: sessionKey)
            if wasSplit && wasSplitDaemon {
                await DaemonClient.shared.detachSession(target: splitKey)
            }
            await self?.refreshDaemonSessions()
        }
    }

    /// Reattaches a detached background `macsshd` session as a local terminal tab.
    @MainActor
    func reattachDaemonSession(_ summary: DaemonSessionSummary, settings: AppSettings? = nil) {
        let resolvedSettings = settings ?? self.settings
        let tabID = UUID(uuidString: summary.sessionKey) ?? UUID()
        if let existing = localTabs.first(where: { $0.id == tabID }) {
            sidebarSelection = .localTab(existing.id)
            return
        }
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
        let sessionKey = id.uuidString
        let splitKey = "\(id.uuidString)-split"
        Task { [weak self] in
            await DaemonClient.shared.closeSession(target: sessionKey)
            await DaemonClient.shared.closeSession(target: splitKey)
            await self?.refreshDaemonSessions()
        }
    }

    /// Closes all local tabs except the specified one.
    func closeOtherLocalTabs(_ keepID: UUID) {
        guard localTabs.contains(where: { $0.id == keepID }) else { return }
        let removedTabs = localTabs.filter { $0.id != keepID }
        let removedIDs = removedTabs.map { $0.id }
        for tab in removedTabs {
            SessionHistoryStore.shared.remove(tabID: tab.id)
            tab.closeSplit(killDaemonSession: false)
            tab.surfaceView.tearDown()
        }
        localTabs.removeAll { $0.id != keepID }
        sidebarSelection = .localTab(keepID)
        persistTabs()
        Task { [weak self] in
            for tabID in removedIDs {
                await DaemonClient.shared.closeSession(target: tabID.uuidString)
                await DaemonClient.shared.closeSession(target: "\(tabID.uuidString)-split")
            }
            await self?.refreshDaemonSessions()
        }
    }

    /// Closes all local tabs positioned below the specified one.
    func closeLocalTabsBelow(_ id: UUID) {
        guard let index = localTabs.firstIndex(where: { $0.id == id }) else { return }
        let removedTabs = Array(localTabs.suffix(from: index + 1))
        let removedIDs = removedTabs.map { $0.id }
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
            for tabID in removedIDs {
                await DaemonClient.shared.closeSession(target: tabID.uuidString)
                await DaemonClient.shared.closeSession(target: "\(tabID.uuidString)-split")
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
            tab.cachedSurface?.tearDown()
            tab.cachedSurface = nil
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

    func exportConnections(to url: URL) {
        ConnectionsStore.export(connections, to: url)
    }

    @discardableResult
    func importConnections(from url: URL, mode: ImportMode) -> Bool {
        guard let imported = ConnectionsStore.import(from: url) else { return false }
        applyImportedConnections(imported, mode: mode)
        return true
    }

    func importConnectionsData(_ data: Data, mode: ImportMode) throws {
        let decoder = JSONDecoder()
        let imported: [SSHConnection]
        do {
            imported = try decoder.decode([SSHConnection].self, from: data)
        } catch {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to decode connections")])
        }
        applyImportedConnections(imported, mode: mode)
    }

    private func applyImportedConnections(_ imported: [SSHConnection], mode: ImportMode) {
        switch mode {
        case .merge:
            connections = mergeConnections(existing: connections, incoming: imported)
        case .replace:
            for tab in openTabs {
                tab.terminalModel.disconnect()
                tab.cachedSurface = nil
                tab.closeSplit()
            }
            for tab in transientTabs.values {
                tab.terminalModel.disconnect()
                tab.cachedSurface = nil
                tab.closeSplit()
            }
            openTabs.removeAll()
            transientTabs.removeAll()
            selectedTabID = nil
            connections = imported
        }
        if let first = connections.first {
            sidebarSelection = .connection(first.id)
        }
        persist()
    }

    private func mergeConnections(existing: [SSHConnection], incoming: [SSHConnection]) -> [SSHConnection] {
        var result = existing
        for item in incoming {
            if result.contains(where: { $0.host == item.host && $0.port == item.port && $0.username == item.username }) {
                continue
            }
            result.append(item)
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
        ConnectionsStore.save(connections)
        persistTabs()
    }

    func persistTabs() {
        let defaults = UserDefaults.standard
        if let selected = selectedTab?.connection.id {
            defaults.set(selected.uuidString, forKey: TabKeys.selectedTabConnection)
        } else {
            defaults.removeObject(forKey: TabKeys.selectedTabConnection)
        }

        let localTabsData = localTabs.map { tab -> [String: String] in
            return [
                "id": tab.id.uuidString,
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

    private static let ansiRegex = try? NSRegularExpression(
        pattern: #"\x1B\[[0-9;?]*[a-zA-Z]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)"#,
        options: []
    )

    /// Strips ANSI escape sequences (SGR, OSC, CSI) for plain text analysis.
    static func stripANSI(_ text: String) -> String {
        guard let regex = ansiRegex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// Saves the scrollback history for all active local terminal tabs.
    @MainActor
    func saveLocalSessionsHistory(settings: AppSettings = AppSettings(), force: Bool = false) {
        guard !isRestoring else { return }
        guard settings.restoreLocalTerminalHistory else { return }
        guard !localTabs.isEmpty else { return }
        if !force {
            let now = Date()
            guard now.timeIntervalSince(lastLocalHistorySaveTime) >= 3.0 else { return }
            lastLocalHistorySaveTime = now
        }
        let store = SessionHistoryStore.shared

        for tab in localTabs {
            // Only persist local scrollback for non-daemon tabs (daemon tabs preserve live scrollback
            // in macsshd's replay buffer) or when restoreLocalTerminalHistory is explicitly used.
            guard !tab.isDaemonBacked else { continue }
            let limit = min(max(settings.scrollbackHistoryLimit, 100), 50_000)
            if let text = tab.surfaceView.readFullVTText(maxLines: limit) ?? tab.surfaceView.readFullText(maxLines: limit) {
                let cleaned = Self.sanitizeHistoryText(text)
                let lines = cleaned.components(separatedBy: "\n").filter { !Self.stripANSI($0).trimmingCharacters(in: .whitespaces).isEmpty }
                
                // If the terminal has been cleared (only 1-3 prompt lines or empty), clear persisted history
                guard lines.count > 3 else {
                    store.remove(tabID: tab.id)
                    continue
                }
                
                let metadata = SessionHistoryStore.Metadata(
                    quittedAt: Date(),
                    tabName: tab.name
                )
                store.save(tabID: tab.id, text: cleaned, metadata: metadata)
            }
        }
    }

    /// Strips transient system banners and legacy divider artifacts from history text.
    static func sanitizeHistoryText(_ rawText: String) -> String {
        let lines = rawText.components(separatedBy: "\n")
        var cleaned: [String] = []
        for line in lines {
            let plainLine = stripANSI(line).trimmingCharacters(in: .whitespaces)
            if plainLine.isEmpty {
                cleaned.append(line)
                continue
            }
            // Strip out synthesized quit/restore dividers (including ANSI color sequences)
            if (plainLine.contains("Quitted at") || plainLine.contains("Restored at")) &&
               (plainLine.contains("───") || plainLine.contains("——")) {
                continue
            }
            // Strip out historical login banners to prevent stacking
            if plainLine.hasPrefix("Last login:") {
                continue
            }
            cleaned.append(line)
        }
        while let first = cleaned.first, stripANSI(first).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cleaned.removeFirst()
        }
        while let last = cleaned.last, stripANSI(last).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cleaned.removeLast()
        }
        return cleaned.joined(separator: "\n")
    }

    private static func shellQuoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Generates a restore bootstrap inline command for a local terminal tab if history is present.
    /// Uses an atomic inline shell pipeline instead of a secondary script to avoid double-spawning
    /// login shells and loading user shell configuration twice.
    @MainActor
    private static func prepareHistoryRestoreCommand(
        tabID: UUID,
        historyText: String,
        quittedAt: Date,
        lineLimit: Int = 1000,
        restoredAt: Date = Date()
    ) -> String? {
        let cleaned = sanitizeHistoryText(historyText)
        guard !cleaned.isEmpty else { return nil }

        let rawLines = cleaned.components(separatedBy: "\n")
        let effectiveLimit = min(max(lineLimit, 100), 5_000)
        let cappedLines = rawLines.count > effectiveLimit ? Array(rawLines.suffix(effectiveLimit)) : rawLines
        guard cappedLines.count > 3 else { return nil }
        let contentToRestore = cappedLines.joined(separator: "\n")

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "MM/dd HH:mm"
        let quitStr = dateFormatter.string(from: quittedAt)
        let restoreStr = dateFormatter.string(from: restoredAt)

        let dividerQuit = "\u{1B}[90m─── >_* Quitted at \(quitStr) ───\u{1B}[0m"
        let dividerRestore = "\u{1B}[90m─── >_* Restored at \(restoreStr) ───\u{1B}[0m"

        let combined = """
        \(contentToRestore)

        \(dividerQuit)

        \(dividerRestore)

        """

        let tmpTxtURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("macssh_restore_\(tabID.uuidString).txt")

        do {
            try ConnectionsStore.writeSecureAtomically(
                Data(combined.utf8),
                to: tmpTxtURL,
                directoryPermissions: nil
            )
        } catch {
            NSLog("[MacSSH] Failed to write restore history file: \(error)")
            return nil
        }

        let userShell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let escapedTxtPath = shellQuoted(tmpTxtURL.path)
        let escapedShell = shellQuoted(userShell)

        // Single-quoted script body with positional parameters avoids double-quote expansion hazards.
        let inlineCommand = "/bin/sh -c 'if [ -f \"$1\" ]; then /bin/cat \"$1\"; /bin/rm -f \"$1\"; fi; exec \"$2\" -l' _ \(escapedTxtPath) \(escapedShell)"

        NSLog("[MacSSH] History restore prepared successfully for tab \(tabID)")
        return inlineCommand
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
        let defaults = UserDefaults.standard
        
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

            // Only write a temp restore file if the tab will actually run a direct shell
            // (when `keepLocalSessionsAlive` uses macsshd, the bridge command takes over and
            // writing a restore file would leak plaintext scrollback in NSTemporaryDirectory).
            let willUseDaemon = settings.keepLocalSessionsAlive
                && DaemonClient.bridgeCommand(
                    sessionKey: uuid.uuidString,
                    title: name,
                    workingDirectory: NSHomeDirectory()
                ) != nil

            var restoreCmd: String? = nil
            if !willUseDaemon,
               settings.restoreLocalTerminalHistory,
               let (historyText, meta) = SessionHistoryStore.shared.load(tabID: uuid) {
                restoreCmd = Self.prepareHistoryRestoreCommand(
                    tabID: uuid,
                    historyText: historyText,
                    quittedAt: meta.quittedAt,
                    lineLimit: settings.scrollbackHistoryLimit
                )
            }

            let built = LocalTerminalTab.makeSurfaceConfig(
                sessionKey: uuid.uuidString,
                title: name,
                workingDirectory: NSHomeDirectory(),
                fallbackCommand: restoreCmd,
                settings: settings
            )

            let surface = GhosttySurfaceView(config: built.config)
            let restoredTab = LocalTerminalTab(
                id: uuid,
                name: name,
                surfaceView: surface,
                isDaemonBacked: built.isDaemonBacked,
                settings: settings
            )
            restoredTab.hasCustomUserTitle = (tabDict["hasCustomUserTitle"] == "1")
            localTabs.append(restoredTab)
        }
        
        if let selectedIDString = defaults.string(forKey: TabKeys.selectedLocalTabID),
           let selectedUUID = UUID(uuidString: selectedIDString),
           localTabs.contains(where: { $0.id == selectedUUID }) {
            self.selectedLocalTabID = selectedUUID
        } else if sidebarSelection == nil, let first = localTabs.first {
            self.sidebarSelection = .localTab(first.id)
        }

        // Remove scrollback files for tabs that no longer exist (privacy + disk).
        SessionHistoryStore.shared.prune(activeTabIDs: Set(localTabs.map { $0.id }))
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

    @MainActor
    func handleURL(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "macssh" else { return }

        var host = ""
        var port = 22
        var explicitUsername: String? = nil

        // Parse macssh://connect?host=xxx&port=xxx&user=xxx
        guard url.host == "connect" else { return }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return }
        guard let queryItems = components.queryItems else { return }

        for item in queryItems {
            if item.name == "host", let val = item.value {
                host = val.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if item.name == "port", let val = item.value, let p = Int(val), (1...65535).contains(p) {
                port = p
            } else if item.name == "user", let val = item.value {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    explicitUsername = trimmed
                }
            }
        }

        // Reject malformed hosts or usernames (including leading `-` OpenSSH option injection).
        guard Self.isValidHost(host) else { return }
        if let explicitUsername, !Self.isValidUsername(explicitUsername) { return }

        // Find existing connection to reuse saved credentials (like Keychain password).
        if let existingConnection = connections.first(where: {
            $0.host.lowercased() == host.lowercased() &&
            $0.port == port &&
            (explicitUsername == nil || $0.username.lowercased() == explicitUsername!.lowercased())
        }) {
            openConnection(existingConnection, autoConnect: true)
            return
        }

        let resolvedUser = explicitUsername ?? "root"
        guard Self.isValidUsername(resolvedUser) else { return }
        // Require explicit user confirmation before persisting and opening an unknown external URL host.
        pendingExternalURLConnection = SSHConnection(
            name: "\(resolvedUser)@\(host)",
            host: host,
            port: port,
            username: resolvedUser
        )
    }

    @MainActor
    func confirmPendingExternalURLConnection() {
        guard let connection = pendingExternalURLConnection else { return }
        pendingExternalURLConnection = nil
        connections.append(connection)
        persist()
        openConnection(connection, autoConnect: true)
    }
}
