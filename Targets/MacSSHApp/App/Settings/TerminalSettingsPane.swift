import SwiftUI

struct TerminalSettingsPane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "Enable Shell Integration (OSC 7 / OSC 133)"), isOn: $settings.shellIntegrationEnabled)
                Toggle(String(localized: "Notify on Long Command Completion"), isOn: $settings.commandCompletionNotification)
                    .disabled(!settings.shellIntegrationEnabled)
            } header: {
                Text(String(localized: "Shell Integration"))
            }

            TerminalHelperSection(settings: settings)

            Section {
                Toggle(String(localized: "Load Previous Terminal History"), isOn: $settings.restoreLocalTerminalHistory)
                if settings.restoreLocalTerminalHistory {
                    Stepper(value: $settings.scrollbackHistoryLimit, in: 1000...50000, step: 1000) {
                        HStack {
                            Text(String(localized: "History Line Limit"))
                            Spacer()
                            Text("\(settings.scrollbackHistoryLimit)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button(role: .destructive, action: clearSavedHistory) {
                        Text(String(localized: "Clear Saved History"))
                    }
                }
            } header: {
                Text(String(localized: "Session History"))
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

    private func clearSavedHistory() {
        SessionHistoryStore.shared.clearAll()
    }
}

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
                DaemonStatusIndicator(status: daemonStatus)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Command Line Tool (macssh)"))
                    Text(installedCLIPath ?? String(localized: "Not Installed"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(installedCLIPath != nil ? String(localized: "Reinstall") : String(localized: "Install"), action: installCLI)
            }
        } header: {
            Text(String(localized: "Terminal Helper & CLI"))
        }
        .task {
            await refreshStatus()
        }
    }

    private func refreshStatus() async {
        installedCLIPath = DaemonClient.shared.installedCLISymlinkPath()
        daemonStatus = await DaemonClient.shared.ping()
    }

    private func installCLI() {
        switch DaemonClient.shared.installCLISymlink() {
        case .success(let path):
            installedCLIPath = path
            ToastManager.shared.show(String(localized: "macssh CLI installed successfully"), preset: .done)
        case .failure(let error):
            ToastManager.shared.show(error.localizedDescription, preset: .error)
        }
    }
}

private struct DaemonStatusIndicator: View {
    let status: (pid: Int32, activeSessionCount: Int)?

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(label)
                .foregroundStyle(.secondary)
        }
    }

    private var dotColor: Color {
        guard let status else { return Color.secondary.opacity(0.5) }
        return status.activeSessionCount > 0 ? .green : .orange
    }

    private var label: String {
        guard let status, status.activeSessionCount > 0 else {
            return String(localized: "Idle")
        }
        return "\(String(localized: "Active")) (\(status.activeSessionCount))"
    }
}
