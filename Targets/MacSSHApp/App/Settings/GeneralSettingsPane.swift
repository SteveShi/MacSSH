import SwiftUI

struct GeneralSettingsPane: View {
    @Bindable var settings: AppSettings

    @State private var availableInputSources: [InputSourceManager.InputSource] = []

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
        }
        .formStyle(.grouped)
        .onAppear(perform: reloadInputSources)
    }

    private func reloadInputSources() {
        availableInputSources = InputSourceManager.enabledInputSources()
    }

    private func handleNotificationsToggle(enabled: Bool) {
        if enabled {
            NotificationService.shared.requestAuthorizationIfNeeded()
        }
    }
}
