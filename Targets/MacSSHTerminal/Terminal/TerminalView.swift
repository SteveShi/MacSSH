import SwiftUI
import AppKit
import MactermKit

@MainActor
final class TerminalMountTracker {
    let token = UUID()
    private weak var mountedTab: SessionTab?

    func attach(to tab: SessionTab) {
        if mountedTab !== tab {
            mountedTab?.deactivateMount(token)
            mountedTab = tab
        }
        tab.activateMount(token)
    }

    func detach() {
        mountedTab?.deactivateMount(token)
        mountedTab = nil
    }
}

struct TerminalView: View {
    let tab: SessionTab
    let settings: AppSettings
    @Bindable var appModel: AppModel
    @State private var mountTracker = TerminalMountTracker()

    private var model: TerminalSessionViewModel {
        tab.terminalModel
    }

    var body: some View {
        @Bindable var model = self.model
        @Bindable var settings = self.settings
        @Bindable var tab = self.tab

        VStack(spacing: 0) {
            if Self.shouldShowUnconnectedPrompt(
                status: model.status,
                isTerminalActive: tab.isTerminalActive,
                isProcessExited: tab.isProcessExited,
                isHostKeyVerified: model.hostKeyVerifiedToken != nil
            ) {
                unconnectedPromptView
            } else {
                let mainTerminal = GhosttyTerminalView(tab: tab, settings: settings)
                    .id("ghostty-\(tab.id)-\(model.hostKeyVerifiedToken?.uuidString ?? "")-\(appModel.reconnectRequests[tab.connection.id]?.uuidString ?? "")")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                
                if tab.isSplit, let splitSurface = tab.splitSurface {
                    let splitView = SurfaceViewHost(surface: splitSurface)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    
                    SplitTerminalLayout(direction: tab.splitDirection) {
                        mainTerminal
                    } split: {
                        splitView
                    }
                } else {
                    mainTerminal
                }
            }

            // Bottom Status Bar placed inside VStack so it never overlaps terminal prompt
            TerminalStatusBar(
                connection: tab.connection,
                status: model.status,
                metrics: model.metrics,
                connectedAt: model.connectedAt ?? tab.connectedAt,
                isDarkMode: settings.isDarkMode,
                isTerminalRunning: tab.isTerminalActive,
                programStatusStore: tab.programStatusStore
            )
        }
        .background(ThemeColors.terminalBackground(isDark: settings.isDarkMode))
        .onAppear {
            mountTracker.attach(to: tab)
        }
        .onDisappear {
            mountTracker.detach()
        }
        .onChange(of: tab.id) { _, _ in
            mountTracker.attach(to: tab)
        }
        .onChange(of: model.hostKeyVerifiedToken) { _, newToken in
            guard newToken != nil else { return }
            if !tab.isTerminalActive {
                tab.cachedSurface?.tearDown()
                tab.cachedSurface = nil
                tab.isProcessExited = false
                tab.connectedAt = Date()
            }
        }
        .navigationTitle("")
        .inspector(isPresented: $tab.showInspector) {
            InspectorContentView(tab: tab, settings: settings, appModel: appModel)
        }
        .inspectorColumnWidth(min: 280, ideal: 340, max: 600)
        .toolbar {
            if #available(macOS 26.0, *) {
                ToolbarItemGroup(placement: .primaryAction) {
                    toolbarActionButtons
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItemGroup(placement: .primaryAction) {
                    toolbarActionButtons
                }
            }
        }
        .confirmationDialog(
            hostKeyPromptTitle,
            isPresented: hostKeyPromptBinding,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Trust and Continue")) {
                model.trustHostKeyAndConnect()
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                model.cancelHostKeyPrompt()
                tab.cachedSurface?.onEvent = nil
                tab.cachedSurface?.tearDown()
                tab.cachedSurface = nil
                tab.isProcessExited = true
            }
        } message: {
            Text(hostKeyPromptMessage)
        }
    }

    // MARK: - Unconnected Prompt View

    static func shouldShowUnconnectedPrompt(
        status: TerminalSessionViewModel.Status,
        isTerminalActive: Bool,
        isProcessExited: Bool,
        isHostKeyVerified: Bool
    ) -> Bool {
        if isTerminalActive {
            return false
        }
        switch status {
        case .connected:
            return false
        case .failed:
            // Host key verification passed; mount Ghostty interactive SSH PTY
            // unless the child ssh process has already exited.
            return !(isHostKeyVerified && !isProcessExited)
        case .idle, .connecting:
            return true
        }
    }

    static func formattedEndpoint(for connection: SSHConnection) -> String {
        "\(connection.username)@\(connection.host):\(connection.port)"
    }

    @ViewBuilder
    private var unconnectedPromptView: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "desktopcomputer")
                .font(.system(size: 48))
                .foregroundStyle(Color.secondary.opacity(0.7))

            VStack(spacing: 6) {
                Text(tab.title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)

                Text(verbatim: Self.formattedEndpoint(for: tab.connection))
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            if case .failed(let reason) = model.status {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            Button {
                startConnection()
            } label: {
                HStack(spacing: 8) {
                    if model.status == .connecting {
                        ProgressView()
                            .controlSize(.small)
                        Text(String(localized: "Connecting..."))
                    } else {
                        Image(systemName: "play.fill")
                        Text(String(localized: "Connect"))
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 18)
                .padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.2, green: 0.85, blue: 0.4))
            .controlSize(.large)
            .disabled(model.status == .connecting)
            .keyboardShortcut(.return, modifiers: [])

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeColors.terminalBackground(isDark: settings.isDarkMode))
    }

    // MARK: - Actions

    static let defaultMountToken = UUID()

    static func activateTab(_ targetTab: SessionTab, token: UUID = defaultMountToken) {
        targetTab.activateMount(token)
    }

    static func deactivateTab(_ targetTab: SessionTab, token: UUID = defaultMountToken) {
        targetTab.deactivateMount(token)
    }

    private func startConnection(forceReconnect: Bool = false) {
        tab.isProcessExited = false
        tab.connectedAt = Date()
        model.appModel = appModel
        model.settings = settings
        model.sftpViewModel.settings = settings
        if !appModel.openTabs.contains(where: { $0.id == tab.id }) {
            appModel.openTabs.append(tab)
            appModel.selectedTabID = tab.id
        }
        if forceReconnect {
            tab.cachedSurface?.onEvent = nil
            tab.cachedSurface?.tearDown()
            tab.cachedSurface = nil
            tab.closeSplit()
            model.reconnect()
        } else {
            model.connect()
        }
    }

    private func stopConnection() {
        appModel.requestDisconnectTab(tab, settings: settings)
    }

    // MARK: - Toolbar Buttons

    @ViewBuilder
    private var toolbarActionButtons: some View {
        @Bindable var tab = self.tab
        let isConnected = model.status == .connected || tab.isTerminalActive

        if !isConnected {
            Button {
                startConnection()
            } label: {
                Label(String(localized: "Connect"), systemImage: "play.fill")
            }
            .help(String(localized: "Start Terminal Session"))
            .disabled(model.status == .connecting)
        } else {
            Button {
                startConnection(forceReconnect: true)
            } label: {
                Label(String(localized: "Reconnect"), systemImage: "arrow.clockwise")
            }
            .help(String(localized: "Restart Terminal Session"))

            if tab.isSplit {
                Button {
                    tab.closeSplit()
                } label: {
                    Label(String(localized: "Close Split"), systemImage: "xmark.square")
                }
                .help(String(localized: "Close Split Pane"))
            }

            Button {
                stopConnection()
            } label: {
                Label(String(localized: "Disconnect"), systemImage: "stop.circle")
            }
            .help(String(localized: "Disconnect Session"))
        }

        Toggle(isOn: $tab.showInspector) {
            Label(String(localized: "SFTP"), systemImage: "sidebar.right")
        }
        .toggleStyle(.button)
        .help(String(localized: "Show SFTP Inspector"))
    }

    private var hostKeyPromptTitle: String {
        guard let prompt = model.hostKeyPrompt else { return "" }
        switch prompt.status {
        case .notFound:
            return String(localized: "Unknown Host Key")
        case .mismatch:
            return String(localized: "Host Key Changed")
        }
    }

    private var hostKeyPromptMessage: String {
        guard let prompt = model.hostKeyPrompt else { return "" }
        switch prompt.status {
        case .notFound(let fingerprint):
            return String(localized: "The authenticity of \(prompt.host) can't be established.\n\nFingerprint: \(fingerprint)\n\nDo you want to trust this host key and continue?")
        case .mismatch(let fingerprint):
            return String(localized: "WARNING: The host key for \(prompt.host) has changed.\n\nNew fingerprint: \(fingerprint)\n\nThis could indicate a man-in-the-middle attack. Only continue if you verified the new key.")
        }
    }

    private var hostKeyPromptBinding: Binding<Bool> {
        Binding(
            get: { model.hostKeyPrompt != nil },
            set: { newValue in
                if !newValue, model.hostKeyPrompt != nil {
                    model.cancelHostKeyPrompt()
                }
            }
        )
    }
}
