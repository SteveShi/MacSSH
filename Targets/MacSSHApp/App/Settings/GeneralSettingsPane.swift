import SwiftUI

struct GeneralSettingsPane: View {
    @Bindable var settings: AppSettings

    @State private var availableInputSources: [InputSourceManager.InputSource] = []
    @State private var finderExtensionStatus: FinderExtensionManager.Status = .notInstalled

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "Confirm before disconnecting"), isOn: $settings.confirmBeforeDisconnect)
                Toggle(String(localized: "Automatically reconnect on failure"), isOn: $settings.autoReconnect)
            } header: {
                Text(String(localized: "App Behavior"))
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
            }

            Section {
                Toggle(String(localized: "Enable Notifications"), isOn: $settings.notificationsEnabled)
                    .onChange(of: settings.notificationsEnabled) { _, enabled in
                        handleNotificationsToggle(enabled: enabled)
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
            }

            Section {
                HStack {
                    Text(String(localized: "Finder Right-Click Menu"))
                    Spacer()
                    Text(finderExtensionStatusLabel)
                        .foregroundStyle(finderExtensionStatus == .enabled ? .green : .secondary)
                }

                HStack {
                    Button(String(localized: "Enable Finder Extension")) {
                        finderExtensionStatus = FinderExtensionManager.enableExtension()
                    }
                    .disabled(finderExtensionStatus == .enabled)

                    Button(String(localized: "Open System Settings…")) {
                        FinderExtensionManager.openExtensionsSettings()
                    }
                }
            } header: {
                Text(String(localized: "Finder Integration"))
            } footer: {
                Text(String(localized: "Adds \"Open in MacSSH\" to Finder's context menu. Even when disabled, right-clicking a folder → Services → Open in MacSSH remains available."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            reloadInputSources()
            refreshFinderExtensionStatus()
        }
    }

    private var finderExtensionStatusLabel: String {
        switch finderExtensionStatus {
        case .enabled:
            String(localized: "Enabled")
        case .disabled:
            String(localized: "Not Enabled")
        case .notInstalled:
            String(localized: "Not Installed")
        }
    }

    private func reloadInputSources() {
        availableInputSources = InputSourceManager.enabledInputSources()
    }

    private func refreshFinderExtensionStatus() {
        finderExtensionStatus = FinderExtensionManager.currentStatus()
    }

    private func handleNotificationsToggle(enabled: Bool) {
        if enabled {
            NotificationService.shared.requestAuthorizationIfNeeded()
        }
    }
}
