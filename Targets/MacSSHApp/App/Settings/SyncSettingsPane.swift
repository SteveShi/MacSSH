import SwiftUI

struct SyncSettingsPane: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    @State private var syncStatus = ""
    @State private var syncSuccess = true
    @State private var isSyncing = false
    @State private var draftMasterPassword = ""
    @State private var draftGithubToken = ""
    @State private var draftGithubGistId = ""
    @State private var draftDropboxToken = ""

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

    private var cleanDropboxToken: String {
        draftDropboxToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "Encrypt Sync Data"), isOn: $settings.syncEncryptData)
                if settings.syncEncryptData {
                    SecureField(String(localized: "Sync Master Password"), text: $draftMasterPassword)
                        .onSubmit(commitCredentials)
                }
            } header: {
                Text(String(localized: "Security"))
            }

            Section {
                SecureField(String(localized: "Personal Access Token"), text: $draftGithubToken)
                    .onSubmit(commitCredentials)
                TextField(String(localized: "Gist ID (Optional)"), text: $draftGithubGistId)
                    .onSubmit(commitCredentials)

                HStack(spacing: 12) {
                    Button(String(localized: "Upload to Gist"), action: uploadToGist)
                        .disabled(isSyncing || cleanGithubToken.isEmpty || (settings.syncEncryptData && draftMasterPassword.isEmpty))

                    Button(String(localized: "Download & Merge"), action: downloadFromGist)
                        .disabled(isSyncing || cleanGithubToken.isEmpty || cleanGistId.isEmpty)
                }
            } header: {
                Text(String(localized: "GitHub Gist"))
            }

            Section {
                SecureField(String(localized: "Access Token"), text: $draftDropboxToken)
                    .onSubmit(commitCredentials)

                HStack(spacing: 12) {
                    Button(String(localized: "Upload to Dropbox"), action: uploadToDropbox)
                        .disabled(isSyncing || cleanDropboxToken.isEmpty || (settings.syncEncryptData && draftMasterPassword.isEmpty))

                    Button(String(localized: "Download & Merge"), action: downloadFromDropbox)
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
        .onAppear(perform: loadDraftCredentials)
        .onDisappear(perform: commitCredentials)
    }

    private func loadDraftCredentials() {
        draftMasterPassword = settings.syncMasterPassword
        draftGithubToken = settings.syncGithubToken
        draftGithubGistId = settings.syncGithubGistId
        draftDropboxToken = settings.syncDropboxToken
    }

    private func commitCredentials() {
        let trimmedGithubToken = cleanGithubToken
        let trimmedGistId = cleanGistId
        let trimmedDropboxToken = cleanDropboxToken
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

    private func uploadToGist() {
        Task { await performGistSync(upload: true) }
    }

    private func downloadFromGist() {
        Task { await performGistSync(upload: false) }
    }

    private func uploadToDropbox() {
        Task { await performDropboxSync(upload: true) }
    }

    private func downloadFromDropbox() {
        Task { await performDropboxSync(upload: false) }
    }

    private func performGistSync(upload: Bool) async {
        guard !isSyncing else { return }
        commitCredentials()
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
                let finalData = try await SyncPayloadDecoder.decode(
                    data,
                    requireEncrypted: settings.syncEncryptData,
                    masterPassword: draftMasterPassword
                )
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
        commitCredentials()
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
                let finalData = try await SyncPayloadDecoder.decode(
                    data,
                    requireEncrypted: settings.syncEncryptData,
                    masterPassword: draftMasterPassword
                )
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
}
