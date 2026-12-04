import SwiftUI
import MactermKit
import MactermKitCore
import Foundation
import SSH2Kit
import ObjectiveC

// MARK: - Surface View Host (persistent surface reuse)

final class SurfaceHostContainerView: NSView {
    var hostedSurface: GhosttySurfaceView? {
        didSet {
            guard hostedSurface !== oldValue else { return }
            oldValue?.setOccluded(true)
            oldValue?.removeFromSuperview()
            if let hostedSurface {
                hostedSurface.translatesAutoresizingMaskIntoConstraints = false
                addSubview(hostedSurface)
                hostedSurface.setOccluded(false)
                NSLayoutConstraint.activate([
                    hostedSurface.leadingAnchor.constraint(equalTo: leadingAnchor),
                    hostedSurface.trailingAnchor.constraint(equalTo: trailingAnchor),
                    hostedSurface.topAnchor.constraint(equalTo: topAnchor),
                    hostedSurface.bottomAnchor.constraint(equalTo: bottomAnchor)
                ])
                if let window = self.window {
                    window.makeFirstResponder(hostedSurface)
                }
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hostedSurface?.setOccluded(window == nil)
    }
}

/// Hosts a pre-existing GhosttySurfaceView without ever creating a new one.
/// Use this when the GhosttySurfaceView is owned by a long-lived model object
/// (SessionTab.cachedSurface, LocalTerminalTab.surfaceView) so that the PTY
/// process survives SwiftUI navigation.
struct SurfaceViewHost: NSViewRepresentable {
    let surface: GhosttySurfaceView

    func makeNSView(context: Context) -> SurfaceHostContainerView {
        let container = SurfaceHostContainerView()
        container.hostedSurface = surface
        return container
    }

    func updateNSView(_ nsView: SurfaceHostContainerView, context: Context) {
        if nsView.hostedSurface !== surface {
            nsView.hostedSurface = surface
        }
    }
}

// MARK: - GhosttyTerminalView (creates a surface on first use, caches it back)

/// Used by TerminalView (SSH) and LocalTerminalView.
/// Pass a `tab`/`localTab` that stores `cachedSurface`/`surfaceView`.
/// On first make, builds configuration and stores the surface on the caller's model.
struct GhosttyTerminalView: NSViewRepresentable {
    var tab: SessionTab? = nil
    let settings: AppSettings

    var configuration: GhosttySurfaceConfiguration {
        var config = GhosttySurfaceConfiguration()
        config.fontSize = Float(settings.fontSize)

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["TERM_PROGRAM"] = "ghostty"
        env["TERM_PROGRAM_VERSION"] = "1.4.0"
        if env["LANG"] == nil || env["LANG"]?.isEmpty == true {
            env["LANG"] = "en_US.UTF-8"
        }
        if env["LC_ALL"] == nil || env["LC_ALL"]?.isEmpty == true {
            env["LC_ALL"] = "en_US.UTF-8"
        }
        let defaultNoProxy = "127.0.0.1,localhost,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12,*.local"
        if let existing = env["no_proxy"], !existing.isEmpty {
            env["no_proxy"] = "\(existing),\(defaultNoProxy)"
        } else {
            env["no_proxy"] = defaultNoProxy
        }
        if let existingUpper = env["NO_PROXY"], !existingUpper.isEmpty {
            env["NO_PROXY"] = "\(existingUpper),\(defaultNoProxy)"
        } else {
            env["NO_PROXY"] = defaultNoProxy
        }
        config.environmentVariables = env

        if let tab = self.tab {
            let connection = tab.connection

            if !connection.usePublicKey,
               let password = KeychainStore.loadPassword(account: connection.keychainAccount),
               !password.isEmpty {
                // Use a fresh per-launch UUID so primary & split panes never collide on temp auth files.
                let launchToken = UUID().uuidString
                let scriptURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("macssh_\(launchToken).exp")
                let pwdURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("macssh_\(launchToken).pwd")
                let scriptPath = scriptURL.path
                let pwdPath = pwdURL.path

                do {
                    try ConnectionsStore.writeSecureAtomically(Data(password.utf8), to: pwdURL, directoryPermissions: nil)
                } catch {
                    // SECURITY: never continue with a half-prepared plaintext
                    // password file. Remove any partial file and fall back to
                    // the interactive ssh command (ssh will prompt for it).
                    NSLog("[MacSSH] Failed to prepare password file; falling back to interactive ssh: \(error)")
                    try? FileManager.default.removeItem(atPath: pwdPath)
                    config.command = Self.sshCommand(for: connection, keyPath: nil)
                    config.workingDirectory = NSHomeDirectory()
                    return config
                }

                // Host key verification is already enforced by KnownHostsStore before launching Ghostty.
                // Use StrictHostKeyChecking=yes and `--` + `-l user` to prevent option injection.
                let expectScript = """
                #!/usr/bin/expect -f
                log_user 0
                set env(NO_PROXY) "127.0.0.1,localhost,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12,*.local"
                set env(no_proxy) "127.0.0.1,localhost,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12,*.local"
                set fp [open \(Self.tclQuoted(pwdPath)) r]
                set pwd [read -nonewline $fp]
                close $fp
                file delete -force \(Self.tclQuoted(pwdPath))
                file delete -force [info script]
                set timeout 30
                spawn /usr/bin/ssh -p \(connection.port) -o StrictHostKeyChecking=yes -l \(Self.tclQuoted(connection.username)) -- \(Self.tclQuoted(connection.host))
                expect {
                    -nocase "*assword:*" { send -- "$pwd\\r" }
                    timeout {}
                    eof { exit }
                }
                set timeout -1
                log_user 1
                interact
                """
                do {
                    try ConnectionsStore.writeSecureAtomically(Data(expectScript.utf8), to: scriptURL, directoryPermissions: nil)
                    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptPath)
                } catch {
                    NSLog("[MacSSH] Failed to write expect script; falling back to interactive ssh: \(error)")
                    try? FileManager.default.removeItem(atPath: pwdPath)
                    try? FileManager.default.removeItem(atPath: scriptPath)
                    config.command = Self.sshCommand(for: connection, keyPath: nil)
                    config.workingDirectory = NSHomeDirectory()
                    return config
                }

                config.command = "/usr/bin/expect \(Self.shellQuoted(scriptPath))"
            } else {
                var keyPath: String? = nil
                if connection.usePublicKey {
                    if let custom = connection.keyPath, !custom.isEmpty {
                        let trimmed = custom.trimmingCharacters(in: .whitespacesAndNewlines)
                        let expanded = (trimmed as NSString).expandingTildeInPath
                        if expanded.hasSuffix(".pub") {
                            let privCandidate = String(expanded.dropLast(4))
                            keyPath = FileManager.default.fileExists(atPath: privCandidate) ? privCandidate : expanded
                        } else {
                            keyPath = expanded
                        }
                    } else {
                        keyPath = connection.defaultKeyPath
                    }
                }
                config.command = Self.sshCommand(for: connection, keyPath: keyPath)
            }
        }

        config.workingDirectory = NSHomeDirectory()
        return config
    }

    /// Builds the plain (non-expect) ssh command line.
    /// SECURITY: uses `StrictHostKeyChecking=yes` (host key is verified upfront via
    /// KnownHostsStore) and `-l <user> -- <host>` to prevent OpenSSH option injection.
    static func sshCommand(for connection: SSHConnection, keyPath: String?) -> String {
        var commandParts = ["/usr/bin/ssh"]
        commandParts.append("-p")
        commandParts.append("\(connection.port)")
        commandParts.append("-o")
        commandParts.append("StrictHostKeyChecking=yes")
        if let keyPath, !keyPath.isEmpty {
            commandParts.append("-i")
            commandParts.append(shellQuoted(keyPath))
        }
        commandParts.append("-l")
        commandParts.append(shellQuoted(connection.username))
        commandParts.append("--")
        commandParts.append(shellQuoted(connection.host))
        return commandParts.joined(separator: " ")
    }

    func makeNSView(context: Context) -> GhosttySurfaceView {
        // If the tab already has a cached surface, return it directly.
        if let cached = tab?.cachedSurface {
            return cached
        }

        let config = configuration
        let surface = GhosttySurfaceView(config: config)
        tab?.cachedSurface = surface
        Self.applyTerminalConfig(
            to: surface,
            fontName: settings.fontName,
            fontSize: settings.fontSize,
            theme: settings.theme,
            vibrancyEnabled: settings.vibrancyEnabled,
            connectionTheme: tab?.connection.themeName,
            appSettings: settings
        )
        
        if let tab = self.tab {
            tab.configureSurfaceEvents(for: surface, isSplitSurface: false)
            setupMenuBuilder(for: surface, sshTab: tab, localTab: nil)
        }
        
        return surface
    }

    func updateNSView(_ nsView: GhosttySurfaceView, context: Context) {
        let coordinator = context.coordinator
        let currentTheme = settings.theme
        let currentVibrancy = settings.vibrancyEnabled
        let currentDark = settings.selectedDarkThemeName
        let currentLight = settings.selectedLightThemeName
        let currentIsDark = settings.isDarkMode
        let currentConnectionTheme = tab?.connection.themeName
        // Skip first updateNSView right after makeNSView when nothing actually changed.
        if coordinator.lastFontName == nil {
            coordinator.lastFontName = settings.fontName
            coordinator.lastFontSize = settings.fontSize
            coordinator.lastTheme = currentTheme
            coordinator.lastIsDark = currentIsDark
            coordinator.lastDarkTheme = currentDark
            coordinator.lastLightTheme = currentLight
            coordinator.lastVibrancyEnabled = currentVibrancy
            coordinator.lastConnectionTheme = currentConnectionTheme
            return
        }
        guard coordinator.lastFontName != settings.fontName
                || coordinator.lastFontSize != settings.fontSize
                || coordinator.lastTheme != currentTheme
                || coordinator.lastIsDark != currentIsDark
                || coordinator.lastDarkTheme != currentDark
                || coordinator.lastLightTheme != currentLight
                || coordinator.lastVibrancyEnabled != currentVibrancy
                || coordinator.lastConnectionTheme != currentConnectionTheme else { return }
        coordinator.lastFontName = settings.fontName
        coordinator.lastFontSize = settings.fontSize
        coordinator.lastTheme = currentTheme
        coordinator.lastIsDark = currentIsDark
        coordinator.lastDarkTheme = currentDark
        coordinator.lastLightTheme = currentLight
        coordinator.lastVibrancyEnabled = currentVibrancy
        coordinator.lastConnectionTheme = currentConnectionTheme
        Self.applyTerminalConfig(
            to: nsView,
            fontName: settings.fontName,
            fontSize: settings.fontSize,
            theme: currentTheme,
            vibrancyEnabled: currentVibrancy,
            connectionTheme: currentConnectionTheme,
            appSettings: settings
        )
    }

    final class TerminalConfigCoordinator {
        var lastFontName: String?
        var lastFontSize: Double?
        var lastTheme: AppSettings.TerminalTheme?
        var lastIsDark: Bool?
        var lastDarkTheme: String?
        var lastLightTheme: String?
        var lastVibrancyEnabled: Bool?
        var lastConnectionTheme: String?
    }

    func makeCoordinator() -> TerminalConfigCoordinator {
        TerminalConfigCoordinator()
    }

    // MARK: - Font Configuration

    /// Applies font-family, font-size, theme and vibrancy to a Ghostty surface using the config-file mechanism.
    static func applyFontConfig(to surface: GhosttySurfaceView, fontName: String, fontSize: Double? = nil) {
        let settings = AppSettings()
        applyTerminalConfig(to: surface, fontName: fontName, fontSize: fontSize, theme: settings.theme, vibrancyEnabled: settings.vibrancyEnabled, appSettings: settings)
    }

    /// Full terminal appearance configuration application (font, font-size, color theme, background vibrancy).
    static func applyTerminalConfig(
        to surface: GhosttySurfaceView,
        fontName: String,
        fontSize: Double? = nil,
        theme: AppSettings.TerminalTheme = .system,
        vibrancyEnabled: Bool = true,
        connectionTheme: String? = nil,
        appSettings: AppSettings? = nil
    ) {
        guard !fontName.isEmpty else { return }
        let safeFontName = sanitizeConfigScalar(fontName)
        var lines: [String] = [
            "clipboard-read = ask",
            "clipboard-write = ask",
            "font-family = \"\"",
            "font-family = \"\(safeFontName)\"",
            "window-padding-x = 10",
            "window-padding-y = 8",
            "window-padding-balance = true",
            "scrollback-compression = true"
        ]
        
        let fallbackFonts = [
            "Symbols Nerd Font",
            "Symbols Nerd Font Mono",
            "JetBrainsMono Nerd Font",
            "JetBrainsMono Nerd Font Mono",
            "FiraCode Nerd Font",
            "FiraCode Nerd Font Mono",
            "Hack Nerd Font",
            "Hack Nerd Font Mono",
            "MesloLGS NF",
            "MesloLGS Nerd Font",
            "MesloLGS Nerd Font Mono",
            "SFMono Nerd Font Mono",
            "Apple Color Emoji"
        ]
        for fallback in fallbackFonts where fallback != fontName {
            lines.append("font-family = \"\(fallback)\"")
        }

        if let fontSize {
            lines.append("font-size = \(String(format: "%.1f", fontSize))")
        }

        let isDark: Bool
        switch theme {
        case .dark:
            isDark = true
        case .light:
            isDark = false
        case .system:
            isDark = AppearanceController.shared.isDark
        }

        let currentSettings = appSettings ?? AppSettings()
        let resolvedTheme = ThemeManager.shared.resolveTheme(
            connectionTheme: connectionTheme,
            isDark: isDark,
            preferredDarkTheme: currentSettings.selectedDarkThemeName,
            preferredLightTheme: currentSettings.selectedLightThemeName
        )

        let bgHex = sanitizeHex(resolvedTheme.background)
        let fgHex = sanitizeHex(resolvedTheme.foreground)
        let cursorHex = sanitizeHex(resolvedTheme.cursorColor ?? (isDark ? ThemeColors.darkCursorHex : ThemeColors.lightCursorHex))
        let cursorTxtHex = sanitizeHex(resolvedTheme.cursorText ?? (isDark ? ThemeColors.darkCursorTextHex : ThemeColors.lightCursorTextHex))
        let selBgHex = sanitizeHex(resolvedTheme.selectionBackground ?? (isDark ? ThemeColors.darkSelectionBgHex : ThemeColors.lightSelectionBgHex))
        let selFgHex = sanitizeHex(resolvedTheme.selectionForeground ?? (isDark ? ThemeColors.darkSelectionFgHex : ThemeColors.lightSelectionFgHex))

        lines.append("background = #\(bgHex)")
        lines.append("foreground = #\(fgHex)")
        lines.append("cursor-color = #\(cursorHex)")
        lines.append("cursor-text = #\(cursorTxtHex)")
        lines.append("selection-background = #\(selBgHex)")
        lines.append("selection-foreground = #\(selFgHex)")

        for (idx, color) in resolvedTheme.palette {
            let colorHex = sanitizeHex(color)
            lines.append("palette = \(idx)=#\(colorHex)")
        }

        // Background vibrancy (Metal glass / opacity)
        if vibrancyEnabled {
            lines.append("background-opacity = 0.85")
            lines.append("background-blur = 20")
        } else {
            lines.append("background-opacity = 1.0")
            lines.append("background-blur = false")
        }

        let configContents = lines.joined(separator: "\n")

        // NOTE: we deliberately do NOT write to ~/.config/ghostty/config —
        // that file belongs to the user. Our terminal config is applied below via
        // the C API with an explicitly loaded temp file.

        // Apply to live surface via C API
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("macssh-term-\(UUID().uuidString).conf")
        do {
            try configContents.write(to: url, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: url) }
            if let nextConfig = ghostty_config_new() {
                ghostty_config_load_file(nextConfig, url.path)
                ghostty_config_finalize(nextConfig)
                if let rawSurface = surface.rawSurface {
                    ghostty_surface_update_config(rawSurface, nextConfig)
                    surface.setColorScheme(isDark: isDark)
                    GhosttyRuntime.shared.setColorScheme(isDark: isDark)
                    surface.needsDisplay = true
                    GhosttyRuntime.shared.setPendingTick()
                    GhosttyRuntime.shared.appTick()
                }
                ghostty_config_free(nextConfig)
            }
        } catch {
            NSLog("[MacSSH] Failed to apply terminal config: \(error)")
        }
    }

    /// Removes stale auth helper files (expect scripts + plaintext password files)
    /// left in the temp dir by a previous session that exited before its expect
    /// script could delete them. Safe to call at launch: no live session's files
    /// exist yet. ponytail: bounds plaintext-password lifetime to one app session.
    static func cleanupStaleAuthFiles() {
        let tmp = NSTemporaryDirectory()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: tmp) else { return }
        for name in names where
            (name.hasPrefix("macssh_") && (name.hasSuffix(".pwd") || name.hasSuffix(".exp"))) ||
            (name.hasPrefix("macssh_restore_") && name.hasSuffix(".txt")) {
            try? FileManager.default.removeItem(atPath: tmp + name)
        }
    }

    private static func sanitizeConfigScalar(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "")
    }

    private static func sanitizeHex(_ value: String) -> String {
        let clean = value.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\r\n"))
        let filtered = String(clean.filter { $0.isHexDigit }.prefix(6))
        return filtered.count == 6 ? filtered : "000000"
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func tclQuoted(_ value: String) -> String {
        var result = "\""
        for character in value {
            switch character {
            case "\\":
                result += "\\\\"
            case "\"":
                result += "\\\""
            case "$":
                result += "\\$"
            case "[":
                result += "\\["
            case "]":
                result += "\\]"
            default:
                result.append(character)
            }
        }
        result += "\""
        return result
    }
}

// MARK: - Associated keys
nonisolated(unsafe) private var menuHandlerKey: UInt8 = 0

// MARK: - Menu Setup Helper
@MainActor
func setupMenuBuilder(for surface: GhosttySurfaceView, sshTab: SessionTab? = nil, localTab: LocalTerminalTab? = nil) {
    let handler = TerminalMenuHandler(surface: surface, sshTab: sshTab, localTab: localTab)
    objc_setAssociatedObject(surface, &menuHandlerKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    
    surface.menuBuilder = { [weak handler] (view, event) in
        guard let handler else { return nil }
        let menu = NSMenu()
        
        let copyItem = NSMenuItem(title: String(localized: "Copy"), action: #selector(view.copyAction(_:)), keyEquivalent: "c")
        copyItem.target = view
        copyItem.isEnabled = view.selectedText != nil
        menu.addItem(copyItem)
        
        let searchItem = NSMenuItem(title: String(localized: "Search with Google"), action: #selector(view.searchWithGoogleAction(_:)), keyEquivalent: "")
        searchItem.target = view
        searchItem.isEnabled = view.selectedText != nil
        menu.addItem(searchItem)
        
        let pasteItem = NSMenuItem(title: String(localized: "Paste"), action: #selector(view.pasteAction(_:)), keyEquivalent: "v")
        pasteItem.target = view
        menu.addItem(pasteItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let splitRight = NSMenuItem(title: String(localized: "Split Right"), action: #selector(TerminalMenuHandler.splitRightAction(_:)), keyEquivalent: "")
        splitRight.target = handler
        menu.addItem(splitRight)
        
        let splitLeft = NSMenuItem(title: String(localized: "Split Left"), action: #selector(TerminalMenuHandler.splitLeftAction(_:)), keyEquivalent: "")
        splitLeft.target = handler
        menu.addItem(splitLeft)
        
        let splitDown = NSMenuItem(title: String(localized: "Split Down"), action: #selector(TerminalMenuHandler.splitDownAction(_:)), keyEquivalent: "")
        splitDown.target = handler
        menu.addItem(splitDown)
        
        let splitUp = NSMenuItem(title: String(localized: "Split Up"), action: #selector(TerminalMenuHandler.splitUpAction(_:)), keyEquivalent: "")
        splitUp.target = handler
        menu.addItem(splitUp)

        if handler.sshTab?.isSplit == true || handler.localTab?.isSplit == true {
            let closeSplit = NSMenuItem(title: String(localized: "Close Split"), action: #selector(TerminalMenuHandler.closeSplitAction(_:)), keyEquivalent: "")
            closeSplit.target = handler
            menu.addItem(closeSplit)
        }
        
        menu.addItem(NSMenuItem.separator())
        
        let resetItem = NSMenuItem(title: String(localized: "Reset Terminal"), action: #selector(TerminalMenuHandler.resetAction(_:)), keyEquivalent: "")
        resetItem.target = handler
        menu.addItem(resetItem)
        
        // SSH-only: Toggle Inspector
        if handler.sshTab != nil {
            let inspectorItem = NSMenuItem(title: String(localized: "Toggle Terminal Inspector"), action: #selector(TerminalMenuHandler.toggleInspectorAction(_:)), keyEquivalent: "")
            inspectorItem.target = handler
            menu.addItem(inspectorItem)
        }
        
        let readOnlyItem = NSMenuItem(title: String(localized: "Terminal Read-only"), action: #selector(TerminalMenuHandler.toggleReadOnlyAction(_:)), keyEquivalent: "")
        readOnlyItem.target = handler
        readOnlyItem.state = view.isReadOnly ? .on : .off
        menu.addItem(readOnlyItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let changeTabTitle = NSMenuItem(title: String(localized: "Change Tab Title..."), action: #selector(TerminalMenuHandler.changeTabTitleAction(_:)), keyEquivalent: "")
        changeTabTitle.target = handler
        menu.addItem(changeTabTitle)
        
        if handler.localTab?.isDaemonBacked == true {
            let detachItem = NSMenuItem(title: String(localized: "Detach to Background"), action: #selector(TerminalMenuHandler.detachToBackgroundAction(_:)), keyEquivalent: "")
            detachItem.target = handler
            menu.addItem(detachItem)
        }
        
        menu.addItem(NSMenuItem.separator())
        
        // SSH-only: AutoFill
        if handler.sshTab != nil {
            let autoFillItem = NSMenuItem(title: String(localized: "AutoFill"), action: nil, keyEquivalent: "")
            let autoFillSubmenu = NSMenu()
            
            let fillUser = NSMenuItem(title: String(localized: "Fill Username"), action: #selector(TerminalMenuHandler.fillUsernameAction(_:)), keyEquivalent: "")
            fillUser.target = handler
            autoFillSubmenu.addItem(fillUser)
            
            let fillPwd = NSMenuItem(title: String(localized: "Fill Password"), action: #selector(TerminalMenuHandler.fillPasswordAction(_:)), keyEquivalent: "")
            fillPwd.target = handler
            autoFillSubmenu.addItem(fillPwd)
            
            autoFillItem.submenu = autoFillSubmenu
            menu.addItem(autoFillItem)
        }
        
        return menu
    }
}

// MARK: - Action Handler
@MainActor
final class TerminalMenuHandler: NSObject {
    weak var surface: GhosttySurfaceView?
    weak var sshTab: SessionTab?
    weak var localTab: LocalTerminalTab?
    
    init(surface: GhosttySurfaceView, sshTab: SessionTab? = nil, localTab: LocalTerminalTab? = nil) {
        self.surface = surface
        self.sshTab = sshTab
        self.localTab = localTab
    }
    
    @objc func splitRightAction(_ sender: Any) {
        sshTab?.split(direction: .right)
        localTab?.split(direction: .right)
    }
    
    @objc func splitLeftAction(_ sender: Any) {
        sshTab?.split(direction: .left)
        localTab?.split(direction: .left)
    }
    
    @objc func splitDownAction(_ sender: Any) {
        sshTab?.split(direction: .down)
        localTab?.split(direction: .down)
    }
    
    @objc func splitUpAction(_ sender: Any) {
        sshTab?.split(direction: .up)
        localTab?.split(direction: .up)
    }

    @objc func closeSplitAction(_ sender: Any) {
        sshTab?.closeSplit()
        localTab?.closeSplit()
    }
    
    @objc func resetAction(_ sender: Any) {
        surface?.resetTerminal()
    }
    
    @objc func toggleInspectorAction(_ sender: Any) {
        sshTab?.showInspector.toggle()
    }
    
    @objc func toggleReadOnlyAction(_ sender: Any) {
        guard let surface else { return }
        surface.isReadOnly.toggle()
    }
    
    @objc func changeTabTitleAction(_ sender: Any) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Change Tab Title")
        alert.informativeText = String(localized: "Enter new title for this tab:")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        input.stringValue = sshTab?.title ?? localTab?.name ?? ""
        alert.accessoryView = input
        
        if alert.runModal() == .alertFirstButtonReturn {
            let val = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !val.isEmpty {
                sshTab?.customTitle = val
                localTab?.name = val
                localTab?.hasCustomUserTitle = true
                AppModel.shared?.persistTabs()
            }
        }
    }
    
    @objc func detachToBackgroundAction(_ sender: Any) {
        guard let localTab else { return }
        AppModel.shared?.detachLocalTab(localTab.id)
    }
    
    @objc func fillUsernameAction(_ sender: Any) {
        guard let tab = sshTab else { return }
        surface?.writeText(tab.connection.username)
    }
    
    @objc func fillPasswordAction(_ sender: Any) {
        guard let tab = sshTab else { return }
        if let password = KeychainStore.loadPassword(account: tab.connection.keychainAccount) {
            surface?.writeText(password)
        }
    }
}
