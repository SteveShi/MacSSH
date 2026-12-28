import SwiftUI

struct TerminalSettingsPane: View {
    @Bindable var settings: AppSettings
    let model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "Enable Shell Integration (OSC 7 / OSC 133)"), isOn: $settings.shellIntegrationEnabled)
                Toggle(String(localized: "Notify on Long Command Completion"), isOn: $settings.commandCompletionNotification)
                    .disabled(!settings.shellIntegrationEnabled)
            } header: {
                Text(String(localized: "Shell Integration"))
            }

            TerminalHelperSection(settings: settings, model: model)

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
    let model: AppModel

    @State private var daemonStatus: DaemonStatus?
    @State private var installedCLIPath: String?
    @State private var isRestartingDaemon = false
    @State private var showRestartConfirmation = false

    var body: some View {
        Section {
            Toggle(String(localized: "Keep Local Sessions Alive in Background"), isOn: $settings.keepLocalSessionsAlive)

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "macsshd Status"))
                    if let status = daemonStatus {
                        Text(String(localized: "PID \(Int(status.pid))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer()
                HStack(spacing: 10) {
                    DaemonStatusIndicator(status: daemonStatus)
                    Button {
                        if (daemonStatus?.activeSessionCount ?? 0) > 0 {
                            showRestartConfirmation = true
                        } else {
                            Task { await performDaemonRestart() }
                        }
                    } label: {
                        if isRestartingDaemon {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(String(localized: "Restart"))
                        }
                    }
                    .disabled(isRestartingDaemon)
                }
            }

            if daemonStatus?.isBinaryMismatched == true {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(String(localized: "The running macsshd binary differs from this app bundle. Restart macsshd to apply updates and current macOS privacy permissions."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshStatus() }
        }
        .alert(String(localized: "Restart macsshd?"), isPresented: $showRestartConfirmation) {
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Restart"), role: .destructive) {
                Task { await performDaemonRestart() }
            }
        } message: {
            Text(String(localized: "Restarting macsshd will terminate \(daemonStatus?.activeSessionCount ?? 0) active background session(s) and restart open local terminal tabs."))
        }
    }

    private func refreshStatus() async {
        installedCLIPath = DaemonClient.shared.installedCLISymlinkPath()
        daemonStatus = await DaemonClient.shared.status()
        model.daemonNeedsRestart = (daemonStatus?.isBinaryMismatched == true)
    }

    private func performDaemonRestart() async {
        isRestartingDaemon = true
        defer { isRestartingDaemon = false }
        switch await model.restartDaemon(settings: settings) {
        case .success(let status):
            daemonStatus = status
            ToastManager.shared.show(
                String(localized: "macsshd restarted"),
                message: String(localized: "PID \(Int(status.pid))"),
                preset: .done
            )
        case .failure(let error):
            ToastManager.shared.show(
                String(localized: "Failed to restart macsshd"),
                message: error.localizedDescription,
                preset: .error
            )
        }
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
    let status: DaemonStatus?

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
        if status.isBinaryMismatched { return .orange }
        return status.activeSessionCount > 0 ? .green : .yellow
    }

    private var label: String {
        guard let status else {
            return String(localized: "Stopped")
        }
        if status.isBinaryMismatched {
            return String(localized: "Outdated")
        }
        if status.activeSessionCount > 0 {
            return "\(String(localized: "Active")) (\(status.activeSessionCount))"
        }
        return String(localized: "Idle")
    }
}
