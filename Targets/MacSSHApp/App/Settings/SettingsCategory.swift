import SwiftUI

enum SettingsThemePickerTarget: String, Identifiable {
    case dark
    case light

    var id: String { rawValue }
}

enum SettingsCategory: String, CaseIterable, Identifiable, Hashable {
    case general
    case appearance
    case terminal
    case sftp
    case data
    case sync
    case about

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return String(localized: "General")
        case .appearance: return String(localized: "Appearance")
        case .terminal: return String(localized: "Terminal")
        case .sftp: return String(localized: "SFTP")
        case .data: return String(localized: "Data")
        case .sync: return String(localized: "Sync")
        case .about: return String(localized: "About")
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintpalette.fill"
        case .terminal: return "terminal.fill"
        case .sftp: return "folder.fill.badge.plus"
        case .data: return "externaldrive.fill"
        case .sync: return "arrow.triangle.2.circlepath"
        case .about: return "info.circle.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: return Color(nsColor: .systemGray)
        case .appearance: return .indigo
        case .terminal: return Color(red: 0.22, green: 0.24, blue: 0.28)
        case .sftp: return .teal
        case .data: return .orange
        case .sync: return .blue
        case .about: return Color(nsColor: .systemGray)
        }
    }

    func matches(query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if label.localizedCaseInsensitiveContains(trimmed) || rawValue.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        return SettingsSearchItem.catalog(for: self).contains { $0.matches(trimmed) }
    }
}

struct SettingsSearchItem: Identifiable, Hashable {
    let id: String
    let title: String
    let category: SettingsCategory
    let keywords: [String]

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if title.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        if category.label.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        return keywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    static var allItems: [SettingsSearchItem] {
        [
            SettingsSearchItem(
                id: "general.language",
                title: String(localized: "Language"),
                category: .general,
                keywords: ["language", "locale", "english", "chinese", "中文", "语言", "简体中文"]
            ),
            SettingsSearchItem(
                id: "general.disconnect",
                title: String(localized: "Confirm before disconnecting"),
                category: .general,
                keywords: ["disconnect", "confirm", "ssh", "behavior"]
            ),
            SettingsSearchItem(
                id: "general.reconnect",
                title: String(localized: "Automatically reconnect on failure"),
                category: .general,
                keywords: ["reconnect", "auto", "network"]
            ),
            SettingsSearchItem(
                id: "general.inputSource",
                title: String(localized: "Default Input Method"),
                category: .general,
                keywords: ["ime", "keyboard", "input", "abc"]
            ),
            SettingsSearchItem(
                id: "general.notifications",
                title: String(localized: "Enable Notifications"),
                category: .general,
                keywords: ["alert", "bell", "notify", "notification"]
            ),
            SettingsSearchItem(
                id: "appearance.mode",
                title: String(localized: "Appearance Mode"),
                category: .appearance,
                keywords: ["dark", "light", "system", "theme"]
            ),
            SettingsSearchItem(
                id: "appearance.darkTheme",
                title: String(localized: "Dark Mode Theme"),
                category: .appearance,
                keywords: ["theme", "color", "scheme", "dark"]
            ),
            SettingsSearchItem(
                id: "appearance.lightTheme",
                title: String(localized: "Light Mode Theme"),
                category: .appearance,
                keywords: ["theme", "color", "scheme", "light"]
            ),
            SettingsSearchItem(
                id: "appearance.vibrancy",
                title: String(localized: "Enable Vibrancy (Glass Effect)"),
                category: .appearance,
                keywords: ["blur", "opacity", "glass", "translucent"]
            ),
            SettingsSearchItem(
                id: "appearance.font",
                title: String(localized: "Font Family"),
                category: .appearance,
                keywords: ["font", "size", "typography", "nerd", "mono"]
            ),
            SettingsSearchItem(
                id: "terminal.autocomplete",
                title: String(localized: "Enable Command Autocomplete Popup"),
                category: .terminal,
                keywords: ["autocomplete", "completion", "popup", "fig", "suggestions", "自动补全", "补全"]
            ),
            SettingsSearchItem(
                id: "terminal.shellIntegration",
                title: String(localized: "Enable Shell Integration (OSC 7 / OSC 133)"),
                category: .terminal,
                keywords: ["osc", "osc7", "osc133", "cwd", "shell"]
            ),
            SettingsSearchItem(
                id: "terminal.keepAlive",
                title: String(localized: "Keep Local Sessions Alive in Background"),
                category: .terminal,
                keywords: ["daemon", "macsshd", "background", "detach", "persistent", "restart", "permissions", "full disk access"]
            ),
            SettingsSearchItem(
                id: "terminal.cli",
                title: String(localized: "Command Line Tool (macssh)"),
                category: .terminal,
                keywords: ["cli", "macssh", "symlink", "usr/local/bin"]
            ),
            SettingsSearchItem(
                id: "terminal.history",
                title: String(localized: "Load Previous Terminal History"),
                category: .terminal,
                keywords: ["history", "scrollback", "restore", "clear"]
            ),
            SettingsSearchItem(
                id: "terminal.engine",
                title: String(localized: "Terminal Engine"),
                category: .terminal,
                keywords: ["ghostty", "metal", "rendering"]
            ),
            SettingsSearchItem(
                id: "sftp.hiddenFiles",
                title: String(localized: "Show hidden files"),
                category: .sftp,
                keywords: ["dotfiles", "sftp", "hidden"]
            ),
            SettingsSearchItem(
                id: "sftp.overwrite",
                title: String(localized: "Overwrite existing files"),
                category: .sftp,
                keywords: ["sftp", "upload", "download", "replace"]
            ),
            SettingsSearchItem(
                id: "data.export",
                title: String(localized: "Export Connections..."),
                category: .data,
                keywords: ["backup", "json", "export"]
            ),
            SettingsSearchItem(
                id: "data.import",
                title: String(localized: "Import Connections..."),
                category: .data,
                keywords: ["restore", "json", "import", "merge"]
            ),
            SettingsSearchItem(
                id: "sync.encrypt",
                title: String(localized: "Encrypt Sync Data"),
                category: .sync,
                keywords: ["password", "master", "encryption", "security"]
            ),
            SettingsSearchItem(
                id: "sync.gist",
                title: String(localized: "GitHub Gist"),
                category: .sync,
                keywords: ["github", "gist", "token", "cloud"]
            ),
            SettingsSearchItem(
                id: "sync.dropbox",
                title: String(localized: "Dropbox"),
                category: .sync,
                keywords: ["dropbox", "token", "cloud"]
            ),
            SettingsSearchItem(
                id: "about.info",
                title: String(localized: "About"),
                category: .about,
                keywords: ["version", "build", "macssh", "copyright"]
            )
        ]
    }

    static func catalog(for category: SettingsCategory) -> [SettingsSearchItem] {
        allItems.filter { $0.category == category }
    }

    static func search(_ query: String) -> [SettingsSearchItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return allItems.filter { $0.matches(trimmed) }
    }
}

struct SettingsSidebarBadge: View {
    let icon: String
    let color: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(color.gradient)
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 22, height: 22)
    }
}
