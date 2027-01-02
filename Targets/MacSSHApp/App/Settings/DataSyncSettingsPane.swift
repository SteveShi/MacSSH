import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DataSyncSettingsPane: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    @State private var pendingImportURL: URL?
    @State private var showImportDialog = false
    @State private var importErrorMessage: String?

    @State private var operationStatus = ""
    @State private var operationSuccess = true
    @State private var isSyncing = false

    @State private var draftMasterPassword = ""
    @State private var draftGithubToken = ""
    @State private var draftGithubGistId = ""

    private static let syncDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    private var cleanGithubToken: String {
        draftGithubToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanGistId: String {
        draftGithubGistId.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanSyncFolderPath: String {
        settings.syncFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displaySyncFolderPath: String {
        (cleanSyncFolderPath as NSString).abbreviatingWithTildeInPath
    }

    private var missingEncryptionPassword: Bool {
        settings.syncEncryptData && draftMasterPassword.isEmpty
    }

    var body: some View {
        Form {
            backupSection
            syncConfigurationSection
            activeProviderSection

            if !operationStatus.isEmpty {
                Section {
                    Text(operationStatus)
                        .foregroundStyle(operationSuccess ? .green : .red)
                        .font(.subheadline)
                        .textSelection(.enabled)
                } header: {
                    Text(String(localized: "Current Operation"))
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: loadDraftCredentials)
        .onDisappear(perform: commitCredentials)
        .onChange(of: settings.syncProvider) { _, _ in
            operationStatus = ""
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
            String(localized: "Import Backup"),
            isPresented: $showImportDialog,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Merge (Recommended)")) {
                confirmImport(mode: .merge)
            }
            Button(String(localized: "Replace All"), role: .destructive) {
                confirmImport(mode: .replace)
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingImportURL = nil
            }
        } message: {
            Text(String(localized: "Choose how to import this backup. 'Merge' adds new connections and snippets while keeping existing items; 'Replace All' overwrites existing items (legacy connections-only files keep your current snippets)."))
        }
    }

    // MARK: - Sections

    private var backupSection: some View {
        Section {
            LabeledContent(String(localized: "Included Data")) {
                Text(String(localized: "\(model.connections.count) connections · \(model.snippets.count) snippets"))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Button(action: exportBackup) {
                    Label(String(localized: "Export Backup..."), systemImage: "square.and.arrow.up")
                }

                Button(action: importBackup) {
                    Label(String(localized: "Import Backup..."), systemImage: "square.and.arrow.down")
                }
            }
        } header: {
            Text(String(localized: "Backup & Restore"))
        } footer: {
            Text(String(localized: "Exports and syncs SSH connections and command snippets. Keychain passwords and private key files are never included. Legacy connections.json files are supported on import."))
        }
    }

    private var syncConfigurationSection: some View {
        Section {
            Picker(String(localized: "Sync Method"), selection: $settings.syncProvider) {
                ForEach(SyncProvider.allCases) { provider in
                    Text(provider.label).tag(provider)
                }
            }

            Toggle(String(localized: "Encrypt Sync Data"), isOn: $settings.syncEncryptData)
            if settings.syncEncryptData {
                SecureField(String(localized: "Sync Master Password"), text: $draftMasterPassword)
                    .onSubmit(commitCredentials)
            }
        } header: {
            Text(String(localized: "Sync"))
        }
    }

    @ViewBuilder
    private var activeProviderSection: some View {
        switch settings.syncProvider {
        case .githubGist:
            gistSection
        case .syncFolder:
            folderSection
        }
    }

    private var gistSection: some View {
        Section {
            SecureField(String(localized: "Personal Access Token"), text: $draftGithubToken)
                .onSubmit(commitCredentials)
            TextField(String(localized: "Gist ID (Optional)"), text: $draftGithubGistId)
                .onSubmit(commitCredentials)

            HStack(spacing: 12) {
                Button(String(localized: "Upload to Gist"), action: uploadToGist)
                    .disabled(isSyncing || cleanGithubToken.isEmpty || missingEncryptionPassword)

                Button(String(localized: "Download & Merge"), action: downloadFromGist)
                    .disabled(isSyncing || cleanGithubToken.isEmpty || cleanGistId.isEmpty)
            }

            providerStatusRows(
                lastTime: settings.syncGistLastTime,
                lastStatus: settings.syncGistLastStatus
            )
        } header: {
            Text(String(localized: "GitHub Gist"))
        } footer: {
            Text(String(localized: "Creates or updates macssh-sync.json in a secret GitHub Gist. Also reads legacy connections.json gists."))
        }
    }

    private var folderSection: some View {
        Section {
            LabeledContent(String(localized: "Folder")) {
                if cleanSyncFolderPath.isEmpty {
                    Text(String(localized: "Not Selected"))
                        .foregroundStyle(.secondary)
                } else {
                    Text(displaySyncFolderPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(cleanSyncFolderPath)
                }
            }

            HStack(spacing: 12) {
                Button(String(localized: "Choose Folder..."), action: chooseSyncFolder)

                if !cleanSyncFolderPath.isEmpty {
                    Button(String(localized: "Reveal in Finder"), action: revealSyncFolder)
                    Button(String(localized: "Clear"), role: .destructive, action: clearSyncFolder)
                }
            }

            HStack(spacing: 12) {
                Button(String(localized: "Upload to Folder"), action: uploadToFolder)
                    .disabled(isSyncing || cleanSyncFolderPath.isEmpty || missingEncryptionPassword)

                Button(String(localized: "Download & Merge"), action: downloadFromFolder)
                    .disabled(isSyncing || cleanSyncFolderPath.isEmpty)
            }

            providerStatusRows(
                lastTime: settings.syncFolderLastTime,
                lastStatus: settings.syncFolderLastStatus
            )
        } header: {
            Text(String(localized: "Sync Folder"))
        } footer: {
            Text(String(localized: "Choose any local or cloud-synced folder (such as iCloud Drive, Dropbox, OneDrive, or Syncthing). Reads and writes macssh-sync.json."))
        }
    }

    @ViewBuilder
    private func providerStatusRows(lastTime: Date?, lastStatus: String) -> some View {
        LabeledContent(String(localized: "Last Sync Time")) {
            if let lastTime {
                Text(Self.syncDateFormatter.string(from: lastTime))
            } else {
                Text(String(localized: "Never"))
                    .foregroundStyle(.secondary)
            }
        }

        if !lastStatus.isEmpty {
            LabeledContent(String(localized: "Last Sync Status")) {
                Text(lastStatus)
            }
        }
    }

    // MARK: - Local Backup & Restore

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "macssh-backup.json"
        panel.title = String(localized: "Export Backup")
        if panel.runModal() == .OK, let url = panel.url {
            if model.exportDataBundle(to: url) {
                ToastManager.shared.show(String(localized: "Backup exported"), preset: .done, duration: 2.0)
            } else {
                ToastManager.shared.show(String(localized: "Failed to export backup"), preset: .error, duration: 3.0)
            }
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.title = String(localized: "Import Backup")
        if panel.runModal() == .OK, let url = panel.url {
            pendingImportURL = url
            showImportDialog = true
        }
    }

    private func confirmImport(mode: ImportMode) {
        guard let url = pendingImportURL else { return }
        if let summary = model.importDataBundle(from: url, mode: mode) {
            ToastManager.shared.show(importSummaryMessage(summary), preset: .done, duration: 2.5)
        } else {
            importErrorMessage = String(localized: "The selected file could not be read or is not a valid MacSSH backup JSON file.")
        }
        pendingImportURL = nil
    }

    private func importSummaryMessage(_ summary: AppModel.DataImportSummary) -> String {
        if let snippetCount = summary.snippetCount {
            return String(localized: "Imported \(summary.connectionCount) connections and \(snippetCount) snippets")
        }
        return String(localized: "Imported \(summary.connectionCount) connections (legacy format)")
    }

    // MARK: - Credentials & Folder Selection

    private func loadDraftCredentials() {
        draftMasterPassword = settings.syncMasterPassword
        draftGithubToken = settings.syncGithubToken
        draftGithubGistId = settings.syncGithubGistId
    }

    private func commitCredentials() {
        let trimmedGithubToken = cleanGithubToken
        let trimmedGistId = cleanGistId
        draftGithubToken = trimmedGithubToken
        draftGithubGistId = trimmedGistId

        if settings.syncMasterPassword != draftMasterPassword {
            settings.syncMasterPassword = draftMasterPassword
        }
        if settings.syncGithubToken != trimmedGithubToken {
            settings.syncGithubToken = trimmedGithubToken
        }
        if settings.syncGithubGistId != trimmedGistId {
            settings.syncGithubGistId = trimmedGistId
        }
    }

    private func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.title = String(localized: "Choose Sync Folder")
        if !cleanSyncFolderPath.isEmpty {
            let expanded = (cleanSyncFolderPath as NSString).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            settings.syncFolderPath = url.path
        }
    }

    private func revealSyncFolder() {
        guard !cleanSyncFolderPath.isEmpty else { return }
        let expanded = (cleanSyncFolderPath as NSString).expandingTildeInPath
        let folderURL = URL(fileURLWithPath: expanded, isDirectory: true)
        if let syncFile = FolderSyncService.resolveDownloadFileURL(in: folderURL) {
            NSWorkspace.shared.activateFileViewerSelecting([syncFile])
        } else {
            NSWorkspace.shared.open(folderURL)
        }
    }

    private func clearSyncFolder() {
        settings.syncFolderPath = ""
    }

    // MARK: - Sync Actions

    private func uploadToGist() {
        Task { await performGistSync(upload: true) }
    }

    private func downloadFromGist() {
        Task { await performGistSync(upload: false) }
    }

    private func uploadToFolder() {
        Task { await performFolderSync(upload: true) }
    }

    private func downloadFromFolder() {
        Task { await performFolderSync(upload: false) }
    }

    private func performGistSync(upload: Bool) async {
        guard !isSyncing else { return }
        commitCredentials()
        isSyncing = true
        defer { isSyncing = false }

        operationStatus = String(localized: "Syncing...")
        operationSuccess = true
        do {
            let password = settings.syncEncryptData ? draftMasterPassword : nil
            if upload {
                let gistId = try await GistSyncService.upload(
                    token: draftGithubToken,
                    gistId: draftGithubGistId,
                    bundle: model.makeDataBundle(),
                    password: password
                )
                draftGithubGistId = gistId
                settings.syncGithubGistId = gistId
                operationStatus = String(localized: "Successfully uploaded to Gist.")
                settings.syncGistLastTime = Date()
                settings.syncGistLastStatus = String(localized: "Upload Succeeded")
            } else {
                let data = try await GistSyncService.download(
                    token: draftGithubToken,
                    gistId: draftGithubGistId
                )
                let finalData = try await SyncPayloadDecoder.decode(
                    data,
                    requireEncrypted: settings.syncEncryptData,
                    masterPassword: draftMasterPassword
                )
                let summary = try model.importDataBundle(finalData, mode: .merge)
                operationStatus = String(localized: "Downloaded and merged from Gist.") + " " + importSummaryMessage(summary)
                settings.syncGistLastTime = Date()
                settings.syncGistLastStatus = String(localized: "Download Succeeded")
            }
        } catch {
            operationSuccess = false
            operationStatus = String(localized: "Gist sync failed: ") + error.localizedDescription
            settings.syncGistLastTime = Date()
            settings.syncGistLastStatus = upload
                ? String(localized: "Upload Failed")
                : String(localized: "Download Failed")
        }
    }

    private func performFolderSync(upload: Bool) async {
        guard !isSyncing else { return }
        commitCredentials()
        isSyncing = true
        defer { isSyncing = false }

        operationStatus = String(localized: "Syncing...")
        operationSuccess = true
        let folderPath = cleanSyncFolderPath
        do {
            let password = settings.syncEncryptData ? draftMasterPassword : nil
            if upload {
                let targetURL = try await FolderSyncService.upload(
                    folderPath: folderPath,
                    bundle: model.makeDataBundle(),
                    password: password
                )
                operationStatus = String(localized: "Saved sync file to \(targetURL.lastPathComponent).")
                settings.syncFolderLastTime = Date()
                settings.syncFolderLastStatus = String(localized: "Upload Succeeded")
            } else {
                let data = try await FolderSyncService.download(folderPath: folderPath)
                let finalData = try await SyncPayloadDecoder.decode(
                    data,
                    requireEncrypted: settings.syncEncryptData,
                    masterPassword: draftMasterPassword
                )
                let summary = try model.importDataBundle(finalData, mode: .merge)
                operationStatus = String(localized: "Downloaded and merged from Sync Folder.") + " " + importSummaryMessage(summary)
                settings.syncFolderLastTime = Date()
                settings.syncFolderLastStatus = String(localized: "Download Succeeded")
            }
        } catch {
            operationSuccess = false
            operationStatus = String(localized: "Sync folder failed: ") + error.localizedDescription
            settings.syncFolderLastTime = Date()
            settings.syncFolderLastStatus = upload
                ? String(localized: "Upload Failed")
                : String(localized: "Download Failed")
        }
    }
}
