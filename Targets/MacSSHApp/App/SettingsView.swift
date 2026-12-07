import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    @Bindable var model: AppModel
    
    enum ThemePickerTarget: String, Identifiable {
        case dark
        case light
        var id: String { rawValue }
    }

    @State private var activeThemeTarget: ThemePickerTarget?
    @State private var pendingImportURL: URL?
    @State private var showImportDialog: Bool = false
    @State private var importMode: ImportMode = .merge
    @State private var syncStatus: String = ""
    @State private var syncSuccess: Bool = true
    @State private var isSyncing: Bool = false
    @State private var importErrorMessage: String?
    @State private var draftMasterPassword: String = ""
    @State private var draftGithubToken: String = ""
    @State private var draftGithubGistId: String = ""
    @State private var draftDropboxToken: String = ""

    private static let syncDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()
    
    private enum Tab: String, CaseIterable, Identifiable {
        case general, appearance, terminal, sftp, data, sync, about
        var id: String { rawValue }
        
        var label: String {
            switch self {
            case .general: return String(localized: "General")
            case .appearance: return String(localized: "Appearance")
            case .terminal: return String(localized: "Terminal")
            case .sftp: return String(localized: "SFTP")
            case .data: return String(localized: "Data")
            case .sync: return String(localized: "Sync")
            case .about: return String(localized: "About")
            }
        }
        
        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .appearance: return "paintpalette"
            case .terminal: return "terminal"
            case .sftp: return "folder.badge.plus"
            case .data: return "square.and.arrow.up.on.square"
            case .sync: return "arrow.triangle.2.circlepath"
            case .about: return "info.circle"
            }
        }
    }
    
    @SceneStorage("settingsSelectedTab") private var selectedTab: Tab = .general

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem {
                    Label(Tab.general.label, systemImage: Tab.general.icon)
                }
                .tag(Tab.general)
            
            AppearanceSettingsTab(settings: settings, activeThemeTarget: $activeThemeTarget)
                .tabItem {
                    Label(Tab.appearance.label, systemImage: Tab.appearance.icon)
                }
                .tag(Tab.appearance)
            
            terminalTab
                .tabItem {
                    Label(Tab.terminal.label, systemImage: Tab.terminal.icon)
                }
                .tag(Tab.terminal)
            
            sftpTab
                .tabItem {
                    Label(Tab.sftp.label, systemImage: Tab.sftp.icon)
                }
                .tag(Tab.sftp)
            
            dataTab
                .tabItem {
                    Label(Tab.data.label, systemImage: Tab.data.icon)
                }
                .tag(Tab.data)
            
            syncTab
                .tabItem {
                    Label(Tab.sync.label, systemImage: Tab.sync.icon)
                }
                .tag(Tab.sync)
            
            aboutTab
                .tabItem {
                    Label(Tab.about.label, systemImage: Tab.about.icon)
                }
                .tag(Tab.about)
        }
        .frame(width: 500, height: 400)
        .sheet(item: $activeThemeTarget) { target in
            switch target {
            case .dark:
                ThemePickerView(selectedThemeName: $settings.selectedDarkThemeName, isDarkTarget: true)
            case .light:
                ThemePickerView(selectedThemeName: $settings.selectedLightThemeName, isDarkTarget: false)
            }
        }
        .alert(
            String(localized: "Import Failed"),
            isPresented: Binding(
                get: { importErrorMessage != nil },
                set: { if !$0 { importErrorMessage = nil } }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) {
                importErrorMessage = nil
            }
        } message: {
            Text(importErrorMessage ?? "")
        }
        .confirmationDialog(
            String(localized: "Import Connections"),
            isPresented: $showImportDialog,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Merge (Recommended)")) {
                importMode = .merge
                confirmImport()
            }
            Button(String(localized: "Replace All"), role: .destructive) {
                importMode = .replace
                confirmImport()
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingImportURL = nil
            }
        } message: {
            Text(String(localized: "Choose how to import connections. 'Merge' will add new connections from the file, while 'Replace All' will remove all existing data first."))
        }
    }
    
    @State private var availableInputSources: [InputSourceManager.InputSource] = []

    private var generalTab: some View {
        Form {
            Section {
                Text(String(localized: "Application behavior and general preferences."))
                    .foregroundStyle(.secondary)
            } header: {
                Text(String(localized: "App Behavior"))
            }
            
            Section {
                Toggle(String(localized: "Confirm before disconnecting"), isOn: $settings.confirmBeforeDisconnect)
                Toggle(String(localized: "Automatically reconnect on failure"), isOn: $settings.autoReconnect)
            }

            Section {
                Picker(String(localized: "Default Input Method"), selection: $settings.defaultInputSourceID) {
                    Text(String(localized: "Do Not Switch")).tag("")
                    ForEach(availableInputSources) { source in
                        Text(source.localizedName).tag(source.id)
                    }
                }
            } header: {
                Text(String(localized: "Input Method"))
            } footer: {
                Text(String(localized: "Automatically switch to the selected input method when the app is activated."))
            }

            Section {
                Toggle(String(localized: "Enable Notifications"), isOn: $settings.notificationsEnabled)
                    .onChange(of: settings.notificationsEnabled) { _, enabled in
                        if enabled {
                            NotificationService.shared.requestAuthorizationIfNeeded()
                        }
                    }
                Group {
                    Toggle(String(localized: "SSH connection events"), isOn: $settings.notifyConnectionEvents)
                    Toggle(String(localized: "SFTP transfer events"), isOn: $settings.notifySFTPEvents)
                    Toggle(String(localized: "Terminal app notifications & process exit"), isOn: $settings.notifyTerminalEvents)
                    Toggle(String(localized: "Terminal Bell"), isOn: $settings.notifyTerminalBell)
                    Toggle(String(localized: "Only when app is in the background"), isOn: $settings.notifyOnlyWhenInactive)
                }
                .disabled(!settings.notificationsEnabled)
            } header: {
                Text(String(localized: "Notifications"))
            } footer: {
                Text(String(localized: "Receive system notifications for connection, transfer, and terminal events."))
            }
        }
        .formStyle(.grouped)
        .onAppear {
            availableInputSources = InputSourceManager.enabledInputSources()
        }
    }
    
    private var terminalTab: some View {
        Form {
            Section {
                Toggle(String(localized: "Enable Shell Integration (OSC 7 / OSC 133)"), isOn: $settings.shellIntegrationEnabled)
                Toggle(String(localized: "Notify on Long Command Completion"), isOn: $settings.commandCompletionNotification)
                    .disabled(!settings.shellIntegrationEnabled)
            } header: {
                Text(String(localized: "Shell Integration"))
            } footer: {
                Text(String(localized: "Enables current working directory reporting for SFTP sync, smart tab titles, and background command completion alerts."))
            }

            TerminalHelperSection(settings: settings)

            Section {
                Toggle(String(localized: "Load Previous Terminal History"), isOn: $settings.restoreLocalTerminalHistory)
                    .disabled(settings.keepLocalSessionsAlive)
                if settings.restoreLocalTerminalHistory && !settings.keepLocalSessionsAlive {
                    Stepper(value: $settings.scrollbackHistoryLimit, in: 1000...50000, step: 1000) {
                        HStack {
                            Text(String(localized: "History Line Limit"))
                            Spacer()
                            Text("\(settings.scrollbackHistoryLimit)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    
                    Button(role: .destructive) {
                        SessionHistoryStore.shared.clearAll()
                    } label: {
                        Text(String(localized: "Clear Saved History"))
                    }
                }
            } header: {
                Text(String(localized: "Session History"))
            } footer: {
                if settings.keepLocalSessionsAlive {
                    Text(String(localized: "Disabled while 'Keep Local Sessions Alive in Background' is active (background daemon preserves live scrollback)."))
                } else {
                    Text(String(localized: "Automatically restores the previous output history and scrollback buffer when reopening local terminal tabs."))
                }
            }

            Section {
                HStack {
                    Text(String(localized: "Terminal Engine"))
                    Spacer()
                    Text(String(localized: "Native Ghostty (Metal)"))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(String(localized: "Rendering"))
            }
        }
        .formStyle(.grouped)
    }
    
    private var sftpTab: some View {
        Form {
            Section {
                Text(String(localized: "Configure SFTP file transfer preferences."))
                    .foregroundStyle(.secondary)
            } header: {
                Text(String(localized: "Transfers"))
            }
            
            Section {
                Toggle(String(localized: "Show hidden files"), isOn: $settings.showHiddenFiles)
                Toggle(String(localized: "Overwrite existing files"), isOn: $settings.overwriteExistingFiles)
            }
        }
        .formStyle(.grouped)
    }

    private var dataTab: some View {
        Form {
            Section {
                Text(String(localized: "Manage your connection data. You can back up all your SSH server configurations to a JSON file and restore them later."))
                    .foregroundStyle(.secondary)
            } header: {
                Text(String(localized: "Backup & Restore"))
            }

            Section {
                Button {
                    exportConnections()
                } label: {
                    Label(String(localized: "Export Connections..."), systemImage: "square.and.arrow.up")
                }
                
                Button {
                    importConnections()
                } label: {
                    Label(String(localized: "Import Connections..."), systemImage: "square.and.arrow.down")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var syncTab: some View {
        Form {
            Section {
                Text(String(localized: "Configure cloud synchronization for all your connection configurations."))
                    .foregroundStyle(.secondary)
            } header: {
                Text(String(localized: "Cloud Sync"))
            }

            Section {
                Toggle(String(localized: "Encrypt Sync Data"), isOn: $settings.syncEncryptData)
                if settings.syncEncryptData {
                    SecureField(String(localized: "Sync Master Password"), text: $draftMasterPassword)
                        .onSubmit { commitSyncCredentials() }
                }
            } header: {
                Text(String(localized: "Security"))
            }

            Section {
                SecureField(String(localized: "Personal Access Token"), text: $draftGithubToken)
                    .onSubmit { commitSyncCredentials() }
                TextField(String(localized: "Gist ID (Optional)"), text: $draftGithubGistId)
                    .onSubmit { commitSyncCredentials() }
                
                let cleanGithubToken = draftGithubToken.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanGistId = draftGithubGistId.trimmingCharacters(in: .whitespacesAndNewlines)

                HStack(spacing: 12) {
                    Button(String(localized: "Upload to Gist")) {
                        Task {
                            await performGistSync(upload: true)
                        }
                    }
                    .disabled(isSyncing || cleanGithubToken.isEmpty || (settings.syncEncryptData && draftMasterPassword.isEmpty))
                    
                    Button(String(localized: "Download & Merge")) {
                        Task {
                            await performGistSync(upload: false)
                        }
                    }
                    .disabled(isSyncing || cleanGithubToken.isEmpty || cleanGistId.isEmpty)
                }
            } header: {
                Text(String(localized: "GitHub Gist"))
            }

            Section {
                SecureField(String(localized: "Access Token"), text: $draftDropboxToken)
                    .onSubmit { commitSyncCredentials() }

                let cleanDropboxToken = draftDropboxToken.trimmingCharacters(in: .whitespacesAndNewlines)

                HStack(spacing: 12) {
                    Button(String(localized: "Upload to Dropbox")) {
                        Task {
                            await performDropboxSync(upload: true)
                        }
                    }
                    .disabled(isSyncing || cleanDropboxToken.isEmpty || (settings.syncEncryptData && draftMasterPassword.isEmpty))
                    
                    Button(String(localized: "Download & Merge")) {
                        Task {
                            await performDropboxSync(upload: false)
                        }
                    }
                    .disabled(isSyncing || cleanDropboxToken.isEmpty)
                }
            } header: {
                Text(String(localized: "Dropbox"))
            }

            Section {
                LabeledContent(String(localized: "Last Sync Time")) {
                    if let lastTime = settings.syncLastTime {
                        Text(Self.syncDateFormatter.string(from: lastTime))
                    } else {
                        Text(String(localized: "Never"))
                            .foregroundStyle(.secondary)
                    }
                }
                
                if !settings.syncLastStatus.isEmpty {
                    LabeledContent(String(localized: "Last Sync Status")) {
                        Text(settings.syncLastStatus)
                    }
                }
            } header: {
                Text(String(localized: "Sync Status"))
            }

            if !syncStatus.isEmpty {
                Section {
                    Text(syncStatus)
                        .foregroundStyle(syncSuccess ? .green : .red)
                        .font(.subheadline)
                        .textSelection(.enabled)
                } header: {
                    Text(String(localized: "Current Operation"))
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            draftMasterPassword = settings.syncMasterPassword
            draftGithubToken = settings.syncGithubToken
            draftGithubGistId = settings.syncGithubGistId
            draftDropboxToken = settings.syncDropboxToken
        }
        .onDisappear {
            commitSyncCredentials()
        }
    }

    private func commitSyncCredentials() {
        let trimmedGithubToken = draftGithubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGistId = draftGithubGistId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDropboxToken = draftDropboxToken.trimmingCharacters(in: .whitespacesAndNewlines)
        draftGithubToken = trimmedGithubToken
        draftGithubGistId = trimmedGistId
        draftDropboxToken = trimmedDropboxToken

        if settings.syncMasterPassword != draftMasterPassword {
            settings.syncMasterPassword = draftMasterPassword
        }
        if settings.syncGithubToken != trimmedGithubToken {
            settings.syncGithubToken = trimmedGithubToken
        }
        if settings.syncGithubGistId != trimmedGistId {
            settings.syncGithubGistId = trimmedGistId
        }
        if settings.syncDropboxToken != trimmedDropboxToken {
            settings.syncDropboxToken = trimmedDropboxToken
        }
    }

    private func decodeSyncedPayload(_ data: Data) async throws -> Data {
        if let contentString = String(data: data, encoding: .utf8), contentString.hasPrefix("MACSSH_ENC:") {
            guard !draftMasterPassword.isEmpty else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Data is encrypted. Please provide your master password.")])
            }
            let decryptedString = try await EncryptionHelper.decryptAsync(
                encryptedText: contentString,
                password: draftMasterPassword
            )
            guard let decryptedData = decryptedString.data(using: .utf8) else {
                throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Failed to convert decrypted text to data")])
            }
            return decryptedData
        }
        if settings.syncEncryptData {
            throw NSError(domain: "MacSSH", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Remote sync data is unencrypted while 'Encrypt Sync Data' is enabled.")])
        }
        return data
    }

    private func performGistSync(upload: Bool) async {
        guard !isSyncing else { return }
        commitSyncCredentials()
        isSyncing = true
        defer { isSyncing = false }

        syncStatus = String(localized: "Syncing...")
        syncSuccess = true
        do {
            let password = settings.syncEncryptData ? draftMasterPassword : nil
            if upload {
                let gistId = try await GistSyncService.upload(
                    token: draftGithubToken,
                    gistId: draftGithubGistId,
                    connections: model.connections,
                    password: password
                )
                draftGithubGistId = gistId
                settings.syncGithubGistId = gistId
                syncStatus = String(localized: "Successfully uploaded to Gist.")
                settings.syncLastTime = Date()
                settings.syncLastStatus = String(localized: "Success (Gist Upload)")
            } else {
                let data = try await GistSyncService.download(
                    token: draftGithubToken,
                    gistId: draftGithubGistId
                )
                let finalData = try await decodeSyncedPayload(data)
                try model.importConnectionsData(finalData, mode: .merge)
                syncStatus = String(localized: "Successfully downloaded and merged from Gist.")
                settings.syncLastTime = Date()
                settings.syncLastStatus = String(localized: "Success (Gist Download)")
            }
        } catch {
            syncSuccess = false
            syncStatus = String(localized: "Gist sync failed: ") + error.localizedDescription
            settings.syncLastTime = Date()
            settings.syncLastStatus = String(localized: "Failed")
        }
    }

    private func performDropboxSync(upload: Bool) async {
        guard !isSyncing else { return }
        commitSyncCredentials()
        isSyncing = true
        defer { isSyncing = false }

        syncStatus = String(localized: "Syncing...")
        syncSuccess = true
        do {
            let password = settings.syncEncryptData ? draftMasterPassword : nil
            if upload {
                try await DropboxSyncService.upload(
                    token: draftDropboxToken,
                    connections: model.connections,
                    password: password
                )
                syncStatus = String(localized: "Successfully uploaded to Dropbox.")
                settings.syncLastTime = Date()
                settings.syncLastStatus = String(localized: "Success (Dropbox Upload)")
            } else {
                let data = try await DropboxSyncService.download(token: draftDropboxToken)
                let finalData = try await decodeSyncedPayload(data)
                try model.importConnectionsData(finalData, mode: .merge)
                syncStatus = String(localized: "Successfully downloaded and merged from Dropbox.")
                settings.syncLastTime = Date()
                settings.syncLastStatus = String(localized: "Success (Dropbox Download)")
            }
        } catch {
            syncSuccess = false
            syncStatus = String(localized: "Dropbox sync failed: ") + error.localizedDescription
            settings.syncLastTime = Date()
            settings.syncLastStatus = String(localized: "Failed")
        }
    }
    
    // MARK: - Handlers
    
    private func exportConnections() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "connections.json"
        panel.title = String(localized: "Export Connections")
        if panel.runModal() == .OK, let url = panel.url {
            if model.exportConnections(to: url) {
                ToastManager.shared.show(String(localized: "Connections exported"), preset: .done, duration: 2.0)
            } else {
                ToastManager.shared.show(String(localized: "Failed to export connections"), preset: .error, duration: 3.0)
            }
        }
    }

    private func importConnections() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.title = String(localized: "Import Connections")
        if panel.runModal() == .OK, let url = panel.url {
            pendingImportURL = url
            showImportDialog = true
        }
    }

    private func confirmImport() {
        guard let url = pendingImportURL else { return }
        if !model.importConnections(from: url, mode: importMode) {
            importErrorMessage = String(localized: "The selected file could not be read or is not a valid MacSSH connections JSON file.")
        }
        pendingImportURL = nil
    }
    
    private var aboutTab: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 64, height: 64)
            
            VStack(spacing: 4) {
                Text(String(localized: "MacSSH"))
                    .font(.title).bold()
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
                Text(String(localized: "Version \(version) (\(build))"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            
            Text(String(localized: "A modern SSH client for macOS."))
                .font(.body)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            
            Divider()
                .padding(.horizontal, 40)
            
            Text(String(localized: "© 2026 Steve"))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

// MARK: - Appearance Settings Tab

private struct AppearanceSettingsTab: View {
    @Bindable var settings: AppSettings
    @Binding var activeThemeTarget: SettingsView.ThemePickerTarget?

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "Appearance Mode"), selection: $settings.theme) {
                    ForEach(AppSettings.TerminalTheme.allCases) { theme in
                        Text(theme.localizedTitle).tag(theme)
                    }
                }

                Button {
                    activeThemeTarget = .dark
                } label: {
                    HStack {
                        Text(String(localized: "Dark Mode Theme"))
                            .foregroundStyle(.primary)
                        Spacer()
                        HStack(spacing: 6) {
                            Text(settings.selectedDarkThemeName)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    activeThemeTarget = .light
                } label: {
                    HStack {
                        Text(String(localized: "Light Mode Theme"))
                            .foregroundStyle(.primary)
                        Spacer()
                        HStack(spacing: 6) {
                            Text(settings.selectedLightThemeName)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Toggle(String(localized: "Enable Vibrancy (Glass Effect)"), isOn: $settings.vibrancyEnabled)
            } header: {
                Text(String(localized: "Theme & Style"))
            } footer: {
                Text(String(localized: "Select distinct color schemes for dark and light modes, and adjust background blur."))
            }

            Section {
                Picker(String(localized: "Font Family"), selection: $settings.fontName) {
                    ForEach(settings.availableFonts, id: \.self) { font in
                        Text(font).tag(font)
                    }
                }
                
                HStack {
                    Text(String(localized: "Font Size"))
                    Slider(value: $settings.fontSize, in: 9...24, step: 1)
                    Text("\(Int(settings.fontSize))")
                        .monospacedDigit()
                        .frame(width: 30)
                }
            } header: {
                Text(String(localized: "Typography"))
            }
        }
        .formStyle(.grouped)
        // Appearance changes already post `.terminalAppearanceDidChange` from AppSettings.didSet,
        // which AppModel observes once to apply settings to all open surfaces.
    }
}

// MARK: - Terminal Helper & CLI Section

private struct TerminalHelperSection: View {
    @Bindable var settings: AppSettings
    @State private var daemonStatus: (pid: Int32, activeSessionCount: Int)?
    @State private var installedCLIPath: String?

    var body: some View {
        Section {
            Toggle(String(localized: "Keep Local Sessions Alive in Background"), isOn: $settings.keepLocalSessionsAlive)

            HStack {
                Text(String(localized: "macsshd Status"))
                Spacer()
                if let status = daemonStatus {
                    if status.activeSessionCount > 0 {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 7, height: 7)
                            Text("\(String(localized: "Active")) (\(status.activeSessionCount))")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                            Text(String(localized: "Idle"))
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.secondary.opacity(0.5))
                            .frame(width: 7, height: 7)
                        Text(String(localized: "Idle"))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Command Line Tool (macssh)"))
                    if let path = installedCLIPath {
                        Text(path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(String(localized: "Not Installed"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(installedCLIPath != nil ? String(localized: "Reinstall") : String(localized: "Install")) {
                    switch DaemonClient.shared.installCLISymlink() {
                    case .success(let path):
                        installedCLIPath = path
                        ToastManager.shared.show(String(localized: "macssh CLI installed successfully"), preset: .done)
                    case .failure(let error):
                        ToastManager.shared.show(error.localizedDescription, preset: .error)
                    }
                }
            }
        } header: {
            Text(String(localized: "Terminal Helper & CLI"))
        } footer: {
            Text(String(localized: "Keeps local terminal sessions alive when tabs or windows are closed. Sessions can be resumed anytime."))
        }
        .onAppear {
            refresh()
        }
    }

    private func refresh() {
        installedCLIPath = DaemonClient.shared.installedCLISymlinkPath()
        Task {
            daemonStatus = await DaemonClient.shared.ping()
        }
    }
}
