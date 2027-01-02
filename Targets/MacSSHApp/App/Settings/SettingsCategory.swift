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
    case dataSync
    case about

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return String(localized: "General")
        case .appearance: return String(localized: "Appearance")
        case .terminal: return String(localized: "Terminal")
        case .sftp: return String(localized: "SFTP")
        case .dataSync: return String(localized: "Data & Sync")
        case .about: return String(localized: "About")
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintpalette.fill"
        case .terminal: return "terminal.fill"
        case .sftp: return "folder.fill.badge.plus"
        case .dataSync: return "arrow.triangle.2.circlepath"
        case .about: return "info.circle.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: return Color(nsColor: .systemGray)
        case .appearance: return .indigo
        case .terminal: return Color(red: 0.22, green: 0.24, blue: 0.28)
        case .sftp: return .teal
        case .dataSync: return .blue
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
                title: String(localized: "Export Backup..."),
                category: .dataSync,
                keywords: ["backup", "json", "export", "connections", "snippets", "数据", "备份", "导出", "片段"]
            ),
            SettingsSearchItem(
                id: "data.import",
                title: String(localized: "Import Backup..."),
                category: .dataSync,
                keywords: ["restore", "json", "import", "merge", "connections", "snippets", "恢复", "导入", "合并"]
            ),
            SettingsSearchItem(
                id: "sync.encrypt",
                title: String(localized: "Encrypt Sync Data"),
                category: .dataSync,
                keywords: ["password", "master", "encryption", "security", "加密", "主密码"]
            ),
            SettingsSearchItem(
                id: "sync.gist",
                title: String(localized: "GitHub Gist"),
                category: .dataSync,
                keywords: ["github", "gist", "token", "cloud", "sync", "同步"]
            ),
            SettingsSearchItem(
                id: "sync.folder",
                title: String(localized: "Sync Folder"),
                category: .dataSync,
                keywords: ["folder", "icloud", "dropbox", "onedrive", "syncthing", "local", "cloud", "sync", "文件夹", "云盘", "同步"]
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
