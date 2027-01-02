import SwiftUI
import Observation
import os
import SSH2Kit

private let settingsLog = Logger(subsystem: "com.steveshi.macssh", category: "AppSettings")

extension Notification.Name {
    static let terminalAppearanceDidChange = Notification.Name("terminalAppearanceDidChange")
    static let commandCompletionSettingsDidChange = Notification.Name("commandCompletionSettingsDidChange")
}

@Observable
final class AppSettings {
    enum AppLanguage: String, CaseIterable, Identifiable, Codable {
        case system
        case english = "en"
        case simplifiedChinese = "zh-Hans"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .system:
                return String(localized: "Follow System")
            case .english:
                return "English"
            case .simplifiedChinese:
                return "简体中文"
            }
        }

        var locale: Locale {
            switch self {
            case .system:
                return .autoupdatingCurrent
            case .english:
                return Locale(identifier: "en")
            case .simplifiedChinese:
                return Locale(identifier: "zh-Hans")
            }
        }

        static func fromAppleLanguages(_ languages: [String]?) -> AppLanguage {
            guard let first = languages?.first?.lowercased() else {
                return .system
            }
            if first.hasPrefix("zh") {
                return .simplifiedChinese
            }
            if first.hasPrefix("en") {
                return .english
            }
            return .system
        }
    }

    enum TerminalTheme: String, CaseIterable, Identifiable, Codable {
        case system
        case light
        case dark

        var id: String { rawValue }

        var localizedTitle: String {
            switch self {
            case .system:
                return String(localized: "Follow System")
            case .light:
                return String(localized: "Light")
            case .dark:
                return String(localized: "Dark")
            }
        }
    }

    /// Resolves whether the current appearance should be dark or light (beige).
    @MainActor
    public var isDarkMode: Bool {
        switch theme {
        case .dark:
            return true
        case .light:
            return false
        case .system:
            // Observable: SwiftUI views and terminal configs re-resolve when the
            // system appearance flips.
            return AppearanceController.shared.isDark
        }
    }

    private enum Keys {
        static let appLanguage = "appLanguage"
        static let fontSize = "terminalFontSize"
        static let fontName = "terminalFontName"
        static let theme = "terminalTheme"
        static let selectedDarkThemeName = "selectedDarkThemeName"
        static let selectedLightThemeName = "selectedLightThemeName"
        static let shellIntegrationEnabled = "shellIntegrationEnabled"
        static let commandCompletionNotification = "commandCompletionNotification"
        static let vibrancyEnabled = "vibrancyEnabled"
        static let defaultInputSourceID = "defaultInputSourceID"
        static let confirmBeforeDisconnect = "confirmBeforeDisconnect"
        static let autoReconnect = "autoReconnect"
        static let showHiddenFiles = "showHiddenFiles"
        static let overwriteExistingFiles = "overwriteExistingFiles"
        static let notificationsEnabled = "notificationsEnabled"
        static let notifyConnectionEvents = "notifyConnectionEvents"
        static let notifySFTPEvents = "notifySFTPEvents"
        static let notifyTerminalEvents = "notifyTerminalEvents"
        static let notifyTerminalBell = "notifyTerminalBell"
        static let notifyOnlyWhenInactive = "notifyOnlyWhenInactive"
        static let syncProvider = "syncProvider"
        static let syncGithubToken = "syncGithubToken"
        static let syncGithubGistId = "syncGithubGistId"
        static let syncGistLastTime = "syncGistLastTime"
        static let syncGistLastStatus = "syncGistLastStatus"
        static let syncFolderPath = "syncFolderPath"
        static let syncFolderLastTime = "syncFolderLastTime"
        static let syncFolderLastStatus = "syncFolderLastStatus"
        static let syncEncryptData = "syncEncryptData"
        static let syncMasterPassword = "syncMasterPassword"
        static let legacySyncLastTime = "syncLastTime"
        static let legacySyncLastStatus = "syncLastStatus"
        static let restoreLocalTerminalHistory = "restoreLocalTerminalHistory"
        static let scrollbackHistoryLimit = "scrollbackHistoryLimit"
        static let keepLocalSessionsAlive = "keepLocalSessionsAlive"
        static let commandCompletionEnabled = "commandCompletionEnabled"
        static let localShellCompletionHookEnabled = "localShellCompletionHookEnabled"
    }

    let launchLanguage: AppLanguage

    var requiresRestartForLanguageChange: Bool {
        appLanguage != launchLanguage
    }

    var appLanguage: AppLanguage {
        didSet {
            Self.applyAppleLanguages(appLanguage)
            save()
        }
    }

    static func applyAppleLanguages(_ language: AppLanguage, defaults: UserDefaults = .standard) {
        switch language {
        case .system:
            defaults.removeObject(forKey: "AppleLanguages")
        case .english:
            defaults.set(["en"], forKey: "AppleLanguages")
        case .simplifiedChinese:
            defaults.set(["zh-Hans"], forKey: "AppleLanguages")
        }
    }

    var fontSize: Double {
        didSet {
            save()
            NotificationCenter.default.post(name: .terminalAppearanceDidChange, object: self)
        }
    }

    var fontName: String {
        didSet {
            save()
            NotificationCenter.default.post(name: .terminalAppearanceDidChange, object: self)
        }
    }

    var theme: TerminalTheme {
        didSet {
            save()
            let newTheme = theme
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    AppearanceController.shared.apply(newTheme)
                }
            } else {
                DispatchQueue.main.async {
                    AppearanceController.shared.apply(newTheme)
                }
            }
            NotificationCenter.default.post(name: .terminalAppearanceDidChange, object: self)
        }
    }

    var selectedDarkThemeName: String {
        didSet {
            save()
            NotificationCenter.default.post(name: .terminalAppearanceDidChange, object: self)
        }
    }

    var selectedLightThemeName: String {
        didSet {
            save()
            NotificationCenter.default.post(name: .terminalAppearanceDidChange, object: self)
        }
    }

    var shellIntegrationEnabled: Bool {
        didSet { save() }
    }

    var commandCompletionNotification: Bool {
        didSet { save() }
    }

    var vibrancyEnabled: Bool {
        didSet {
            save()
            NotificationCenter.default.post(name: .terminalAppearanceDidChange, object: self)
        }
    }


    var defaultInputSourceID: String {
        didSet { save() }
    }

    var confirmBeforeDisconnect: Bool {
        didSet { save() }
    }

    var autoReconnect: Bool {
        didSet { save() }
    }

    var showHiddenFiles: Bool {
        didSet { save() }
    }

    var overwriteExistingFiles: Bool {
        didSet { save() }
    }

    // MARK: - Notifications

    var notificationsEnabled: Bool {
        didSet { save() }
    }

    var notifyConnectionEvents: Bool {
        didSet { save() }
    }

    var notifySFTPEvents: Bool {
        didSet { save() }
    }

    var notifyTerminalEvents: Bool {
        didSet { save() }
    }

    var notifyTerminalBell: Bool {
        didSet { save() }
    }

    var notifyOnlyWhenInactive: Bool {
        didSet { save() }
    }

    // MARK: - Sync secrets (stored in Keychain, never in UserDefaults)

    private enum SyncSecretAccounts {
        static let githubToken = "sync.github.token"
        static let masterPassword = "sync.master.password"
    }

    private static let secretCacheLock = NSLock()
    private nonisolated(unsafe) static var secretCache: [String: String] = [:]

    /// Loads a secret from an in-process cache backed by Keychain; migrates one-time from a legacy
    /// plaintext UserDefaults entry if present. Avoids synchronous Keychain XPC calls on repeated `AppSettings()` inits.
    private static func loadSecret(account: String, legacyKey: String) -> String {
        secretCacheLock.lock()
        if let cached = secretCache[account] {
            secretCacheLock.unlock()
            return cached
        }
        secretCacheLock.unlock()

        let resolved: String
        if let stored = KeychainStore.loadPassword(account: account), !stored.isEmpty {
            resolved = stored
        } else if let legacy = UserDefaults.standard.string(forKey: legacyKey), !legacy.isEmpty {
            if KeychainStore.savePassword(legacy, account: account) {
                UserDefaults.standard.removeObject(forKey: legacyKey)
            }
            resolved = legacy
        } else {
            resolved = ""
        }

        if !resolved.isEmpty {
            secretCacheLock.lock()
            secretCache[account] = resolved
            secretCacheLock.unlock()
        }
        return resolved
    }

    private static func storeSecret(_ value: String, account: String) {
        secretCacheLock.lock()
        secretCache[account] = value
        secretCacheLock.unlock()

        if value.isEmpty {
            KeychainStore.deletePassword(account: account)
        } else if !KeychainStore.savePassword(value, account: account) {
            settingsLog.warning("Failed to save Keychain secret for account \(account, privacy: .public)")
        }
    }

    var syncProvider: SyncProvider {
        didSet { save() }
    }

    var syncGithubToken: String {
        didSet { Self.storeSecret(syncGithubToken, account: SyncSecretAccounts.githubToken) }
    }

    var syncGithubGistId: String {
        didSet { save() }
    }

    var syncGistLastTime: Date? {
        didSet { save() }
    }

    var syncGistLastStatus: String {
        didSet { save() }
    }

    var syncFolderPath: String {
        didSet { save() }
    }

    var syncFolderLastTime: Date? {
        didSet { save() }
    }

    var syncFolderLastStatus: String {
        didSet { save() }
    }

    var syncEncryptData: Bool {
        didSet { save() }
    }

    var syncMasterPassword: String {
        didSet { Self.storeSecret(syncMasterPassword, account: SyncSecretAccounts.masterPassword) }
    }

    var restoreLocalTerminalHistory: Bool {
        didSet { save() }
    }

    var scrollbackHistoryLimit: Int {
        didSet { save() }
    }

    var keepLocalSessionsAlive: Bool {
        didSet { save() }
    }

    var commandCompletionEnabled: Bool {
        didSet {
            save()
            NotificationCenter.default.post(name: .commandCompletionSettingsDidChange, object: self)
        }
    }

    var localShellCompletionHookEnabled: Bool {
        didSet { save() }
    }

    static func appDomainAppleLanguages(defaults: UserDefaults = .standard) -> [String]? {
        guard let domainName = Bundle.main.bundleIdentifier, !domainName.isEmpty else {
            return nil
        }
        return defaults.persistentDomain(forName: domainName)?["AppleLanguages"] as? [String]
    }

    init() {
        let defaults = UserDefaults.standard
        let resolvedLanguage: AppLanguage
        if let rawLang = defaults.string(forKey: Keys.appLanguage),
           let parsedLang = AppLanguage(rawValue: rawLang) {
            resolvedLanguage = parsedLang
        } else {
            resolvedLanguage = AppLanguage.fromAppleLanguages(Self.appDomainAppleLanguages(defaults: defaults))
        }
        launchLanguage = resolvedLanguage
        appLanguage = resolvedLanguage
        let savedSize = defaults.double(forKey: Keys.fontSize)
        fontSize = savedSize == 0 ? 13 : savedSize
        fontName = defaults.string(forKey: Keys.fontName) ?? "SF Mono"
        if let raw = defaults.string(forKey: Keys.theme), let theme = TerminalTheme(rawValue: raw) {
            self.theme = theme
        } else {
            self.theme = .system
        }
        selectedDarkThemeName = defaults.string(forKey: Keys.selectedDarkThemeName) ?? "GitHub Dark"
        selectedLightThemeName = defaults.string(forKey: Keys.selectedLightThemeName) ?? "GitHub Light"
        shellIntegrationEnabled = defaults.object(forKey: Keys.shellIntegrationEnabled) as? Bool ?? true
        commandCompletionNotification = defaults.object(forKey: Keys.commandCompletionNotification) as? Bool ?? true
        vibrancyEnabled = defaults.object(forKey: Keys.vibrancyEnabled) as? Bool ?? true
        defaultInputSourceID = defaults.string(forKey: Keys.defaultInputSourceID) ?? ""
        confirmBeforeDisconnect = defaults.object(forKey: Keys.confirmBeforeDisconnect) as? Bool ?? true
        autoReconnect = defaults.object(forKey: Keys.autoReconnect) as? Bool ?? false
        showHiddenFiles = defaults.object(forKey: Keys.showHiddenFiles) as? Bool ?? false
        overwriteExistingFiles = defaults.object(forKey: Keys.overwriteExistingFiles) as? Bool ?? true
        restoreLocalTerminalHistory = defaults.object(forKey: Keys.restoreLocalTerminalHistory) as? Bool ?? true
        let savedLimit = defaults.integer(forKey: Keys.scrollbackHistoryLimit)
        scrollbackHistoryLimit = savedLimit == 0 ? 10000 : savedLimit
        keepLocalSessionsAlive = defaults.object(forKey: Keys.keepLocalSessionsAlive) as? Bool ?? true
        commandCompletionEnabled = defaults.object(forKey: Keys.commandCompletionEnabled) as? Bool ?? true
        localShellCompletionHookEnabled = defaults.object(forKey: Keys.localShellCompletionHookEnabled) as? Bool ?? true
        notificationsEnabled = defaults.object(forKey: Keys.notificationsEnabled) as? Bool ?? true
        notifyConnectionEvents = defaults.object(forKey: Keys.notifyConnectionEvents) as? Bool ?? true
        notifySFTPEvents = defaults.object(forKey: Keys.notifySFTPEvents) as? Bool ?? true
        notifyTerminalEvents = defaults.object(forKey: Keys.notifyTerminalEvents) as? Bool ?? true
        notifyTerminalBell = defaults.object(forKey: Keys.notifyTerminalBell) as? Bool ?? false
        notifyOnlyWhenInactive = defaults.object(forKey: Keys.notifyOnlyWhenInactive) as? Bool ?? true
        if let rawProvider = defaults.string(forKey: Keys.syncProvider),
           let provider = SyncProvider(rawValue: rawProvider) {
            syncProvider = provider
        } else {
            syncProvider = .githubGist
        }
        syncGithubToken = Self.loadSecret(account: SyncSecretAccounts.githubToken, legacyKey: Keys.syncGithubToken)
        syncGithubGistId = defaults.string(forKey: Keys.syncGithubGistId) ?? ""
        let storedGistTime = defaults.object(forKey: Keys.syncGistLastTime) as? Date
        let storedGistStatus = defaults.string(forKey: Keys.syncGistLastStatus) ?? ""
        if storedGistTime == nil && storedGistStatus.isEmpty,
           let legacyStatus = defaults.string(forKey: Keys.legacySyncLastStatus),
           legacyStatus.localizedCaseInsensitiveContains("Gist") {
            syncGistLastTime = defaults.object(forKey: Keys.legacySyncLastTime) as? Date
            syncGistLastStatus = legacyStatus
        } else {
            syncGistLastTime = storedGistTime
            syncGistLastStatus = storedGistStatus
        }
        syncFolderPath = defaults.string(forKey: Keys.syncFolderPath) ?? ""
        syncFolderLastTime = defaults.object(forKey: Keys.syncFolderLastTime) as? Date
        syncFolderLastStatus = defaults.string(forKey: Keys.syncFolderLastStatus) ?? ""
        syncEncryptData = defaults.object(forKey: Keys.syncEncryptData) as? Bool ?? false
        syncMasterPassword = Self.loadSecret(account: SyncSecretAccounts.masterPassword, legacyKey: Keys.syncMasterPassword)
    }

    private static let cachedAvailableFontsLock = NSLock()
    private nonisolated(unsafe) static var cachedAvailableFonts: [String]?

    var availableFonts: [String] {
        Self.cachedAvailableFontsLock.lock()
        if let cached = Self.cachedAvailableFonts {
            Self.cachedAvailableFontsLock.unlock()
            return cached
        }
        Self.cachedAvailableFontsLock.unlock()

        let families = NSFontManager.shared.availableFontFamilies
        let keywords = ["mono", "nerd", "code", "console", "terminal", "courier", "menlo", "monaco", "jetbrains", "fira", "hack", "source", "cascadia", "inconsolata", "meslo", "symbols"]
        let monospaced = families.filter { family in
            let lower = family.lowercased()
            if keywords.contains(where: { lower.contains($0) }) { return true }
            guard let font = NSFont(name: family, size: 13) else { return false }
            return font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace)
        }
        // Prioritize fonts commonly bundled with Nerd Font / Powerline glyph support
        let preferred = [
            "JetBrains Mono",
            "JetBrainsMono Nerd Font",
            "JetBrainsMono Nerd Font Mono",
            "Fira Code",
            "FiraCode Nerd Font",
            "FiraCode Nerd Font Mono",
            "Hack",
            "Hack Nerd Font",
            "Hack Nerd Font Mono",
            "Source Code Pro",
            "SauceCodePro Nerd Font",
            "SauceCodePro Nerd Font Mono",
            "Cascadia Code",
            "CaskaydiaCove Nerd Font",
            "CaskaydiaCove Nerd Font Mono",
            "Inconsolata",
            "Inconsolata Nerd Font",
            "Inconsolata Nerd Font Mono",
            "MesloLGS NF",
            "MesloLGS Nerd Font",
            "MesloLGS Nerd Font Mono",
            "SFMono Nerd Font Mono",
            "Symbols Nerd Font",
            "Symbols Nerd Font Mono",
            "SF Mono",
            "Menlo",
            "Monaco"
        ]
        let top = preferred.filter { monospaced.contains($0) }
        let rest = monospaced.filter { !preferred.contains($0) }.sorted()
        let result = top + rest
        let resolved = result.isEmpty ? ["SF Mono", "Menlo", "Monaco"] : result

        Self.cachedAvailableFontsLock.lock()
        Self.cachedAvailableFonts = resolved
        Self.cachedAvailableFontsLock.unlock()
        return resolved
    }

    private func save() {
        let defaults = UserDefaults.standard
        defaults.set(appLanguage.rawValue, forKey: Keys.appLanguage)
        defaults.set(fontSize, forKey: Keys.fontSize)
        defaults.set(fontName, forKey: Keys.fontName)
        defaults.set(theme.rawValue, forKey: Keys.theme)
        defaults.set(selectedDarkThemeName, forKey: Keys.selectedDarkThemeName)
        defaults.set(selectedLightThemeName, forKey: Keys.selectedLightThemeName)
        defaults.set(shellIntegrationEnabled, forKey: Keys.shellIntegrationEnabled)
        defaults.set(commandCompletionNotification, forKey: Keys.commandCompletionNotification)
        defaults.set(vibrancyEnabled, forKey: Keys.vibrancyEnabled)
        defaults.set(defaultInputSourceID, forKey: Keys.defaultInputSourceID)
        defaults.set(confirmBeforeDisconnect, forKey: Keys.confirmBeforeDisconnect)
        defaults.set(autoReconnect, forKey: Keys.autoReconnect)
        defaults.set(showHiddenFiles, forKey: Keys.showHiddenFiles)
        defaults.set(overwriteExistingFiles, forKey: Keys.overwriteExistingFiles)
        defaults.set(notificationsEnabled, forKey: Keys.notificationsEnabled)
        defaults.set(notifyConnectionEvents, forKey: Keys.notifyConnectionEvents)
        defaults.set(notifySFTPEvents, forKey: Keys.notifySFTPEvents)
        defaults.set(notifyTerminalEvents, forKey: Keys.notifyTerminalEvents)
        defaults.set(notifyTerminalBell, forKey: Keys.notifyTerminalBell)
        defaults.set(notifyOnlyWhenInactive, forKey: Keys.notifyOnlyWhenInactive)
        // NOTE: syncGithubToken / syncMasterPassword are
        // secrets — persisted to the Keychain, never to UserDefaults.
        defaults.set(syncProvider.rawValue, forKey: Keys.syncProvider)
        defaults.set(syncGithubGistId, forKey: Keys.syncGithubGistId)
        defaults.set(syncGistLastTime, forKey: Keys.syncGistLastTime)
        defaults.set(syncGistLastStatus, forKey: Keys.syncGistLastStatus)
        defaults.set(syncFolderPath, forKey: Keys.syncFolderPath)
        defaults.set(syncFolderLastTime, forKey: Keys.syncFolderLastTime)
        defaults.set(syncFolderLastStatus, forKey: Keys.syncFolderLastStatus)
        defaults.set(syncEncryptData, forKey: Keys.syncEncryptData)
        defaults.set(restoreLocalTerminalHistory, forKey: Keys.restoreLocalTerminalHistory)
        defaults.set(scrollbackHistoryLimit, forKey: Keys.scrollbackHistoryLimit)
        defaults.set(keepLocalSessionsAlive, forKey: Keys.keepLocalSessionsAlive)
        defaults.set(commandCompletionEnabled, forKey: Keys.commandCompletionEnabled)
        defaults.set(localShellCompletionHookEnabled, forKey: Keys.localShellCompletionHookEnabled)
        // NOTE: showLocalInspector / showRemoteInspector are written directly by
        // their own didSet and by tab toggles so saving unrelated settings never
        // overwrites the user's current inspector visibility preference.
    }
}
