import SwiftUI
import MactermKit

@main
struct MacSSHApp: App {
    @NSApplicationDelegateAdaptor(MacSSHAppDelegate.self) private var appDelegate
    @StateObject private var updater = Updater()
    @State private var model: AppModel
    @State private var settings: AppSettings
    @State private var hasCheckedDaemonOnLaunch = false

    init() {
        // Ensure Ghostty is initialized on the main thread BEFORE any surfaces are created
        _ = GhosttyRuntime.shared
        // Purge any plaintext password / expect / restore files leaked by a prior crash.
        GhosttyTerminalView.cleanupStaleAuthFiles()
        // Apply the persisted appearance app-wide before any window or surface is created.
        let initialSettings = AppSettings()
        AppearanceController.shared.apply(initialSettings.theme)
        _settings = State(initialValue: initialSettings)
        _model = State(initialValue: AppModel(settings: initialSettings))
    }

    var body: some Scene {
        WindowGroup(id: "MacSSHMainWindow") {
            ContentView(model: model, settings: settings)
                .environment(\.locale, settings.appLanguage.locale)
                .onAppear {
                    appDelegate.attach(model: model, settings: settings)
                    NotificationService.shared.configure(settings: settings)
                    GhosttyRuntime.shared.onTerminalEvent = { event in
                        MainActor.assumeIsolated {
                            NotificationService.shared.notifyTerminal(event)
                        }
                    }
                    GhosttyRuntime.shared.onSurfaceFocused = {
                        MainActor.assumeIsolated {
                            guard !settings.defaultInputSourceID.isEmpty else { return }
                            InputSourceManager.applyDefaultInputSource(id: settings.defaultInputSourceID)
                        }
                    }
                    GhosttyRuntime.shared.onSurfaceResigned = {
                        MainActor.assumeIsolated {
                            model.saveLocalSessionsHistory(settings: settings)
                        }
                    }
                    GhosttyRuntime.shared.openURLHandler = { url, _ in
                        MainActor.assumeIsolated {
                            let alert = NSAlert()
                            alert.messageText = String(localized: "Open External Link?")
                            alert.informativeText = url.absoluteString
                            let openButton = alert.addButton(withTitle: String(localized: "Open"))
                            let cancelButton = alert.addButton(withTitle: String(localized: "Cancel"))
                            openButton.keyEquivalent = ""
                            cancelButton.keyEquivalent = "\r"
                            if alert.runModal() == .alertFirstButtonReturn {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    NotificationService.shared.requestAuthorizationIfNeeded()
                    if !hasCheckedDaemonOnLaunch {
                        hasCheckedDaemonOnLaunch = true
                        Task {
                            await model.checkDaemonStatusOnLaunch()
                        }
                    }
                }
                .onOpenURL { url in
                    appDelegate.handleIncomingURL(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    model.saveLocalSessionsHistory(settings: settings)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.saveLocalSessionsHistory(settings: settings, force: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
                    if let window = notification.object as? NSWindow, window === NSApp.mainWindow {
                        model.saveLocalSessionsHistory(settings: settings)
                    }
                }
        }
        .defaultSize(
            width: WindowFrameStore.initialDefaultSize.width,
            height: WindowFrameStore.initialDefaultSize.height
        )
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandGroup(after: .appInfo) {
                Button(String(localized: "Check for Updates...")) {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
            }

            CommandGroup(replacing: .help) {
                Button(String(localized: "What's New in MacSSH")) {
                    model.showingWhatsNew = true
                }
            }

            CommandMenu(String(localized: "Session")) {
                Button(String(localized: "Reconnect")) {
                    model.reconnectActiveRemoteSession()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.sidebarSelection?.isLocalTerminal == true || model.activeRemoteConnection == nil)

                Button(String(localized: "Detach Tab to Background")) {
                    if let id = model.selectedLocalTabID {
                        model.detachLocalTab(id)
                    }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(
                    model.sidebarSelection?.isLocalTerminal != true ||
                    model.selectedLocalTabID == nil ||
                    model.activeLocalTab?.isDaemonBacked != true
                )

                Button(String(localized: "Clear Terminal")) {
                    model.clearCurrentTerminal()
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(model.sidebarSelection?.isLocalTerminal == true
                          ? model.selectedLocalTabID == nil
                          : model.activeRemoteTab == nil)

                Button(String(localized: "Close Tab")) {
                    if model.sidebarSelection?.isLocalTerminal == true,
                       let id = model.selectedLocalTabID {
                        model.removeLocalTab(id)
                    } else if let tab = model.activeRemoteTab {
                        model.requestCloseTab(tab.id, settings: settings)
                    }
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(model.sidebarSelection?.isLocalTerminal == true
                          ? model.localTabs.count <= 1
                          : model.activeRemoteTab == nil)
            }
            
            CommandMenu(String(localized: "Tab")) {
                Button(String(localized: "Next Tab")) {
                    model.nextTab()
                }
                .keyboardShortcut("]", modifiers: .command)
                
                Button(String(localized: "Previous Tab")) {
                    model.previousTab()
                }
                .keyboardShortcut("[", modifiers: .command)

                Button(String(localized: "Rename Tab")) {
                    if let id = model.selectedLocalTabID,
                       let tab = model.localTabs.first(where: { $0.id == id }) {
                        tab.isRenaming = true
                    }
                }
                .disabled(model.sidebarSelection?.isLocalTerminal != true || model.selectedLocalTabID == nil)

                Divider()
                
                if model.sidebarSelection?.isLocalTerminal == true {
                    // Show Local Terminal tabs
                    let tabs = Array(model.localTabs.prefix(9))
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        Button(tab.name) {
                            model.selectTab(at: index)
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    }
                } else if !model.openTabs.isEmpty {
                    // Show SSH session tabs (if any exist)
                    let tabs = Array(model.openTabs.prefix(9))
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        Button(tab.title) {
                            model.selectTab(at: index)
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    }
                }
            }
        }

        Settings {
            SettingsView(settings: settings, model: model)
                .environment(\.locale, settings.appLanguage.locale)
                .overlay(alignment: .bottom) {
                    ToastOverlayView()
                }
        }
    }
}
