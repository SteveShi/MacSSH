import SwiftUI

struct AppearanceSettingsPane: View {
    @Bindable var settings: AppSettings
    @Binding var activeThemeTarget: SettingsThemePickerTarget?

    var body: some View {
        Form {
            Section {
                Picker(String(localized: "Appearance Mode"), selection: $settings.theme) {
                    ForEach(AppSettings.TerminalTheme.allCases) { theme in
                        Text(theme.localizedTitle).tag(theme)
                    }
                }

                ThemePickerRow(
                    title: String(localized: "Dark Mode Theme"),
                    selectedThemeName: settings.selectedDarkThemeName,
                    action: selectDarkTheme
                )

                ThemePickerRow(
                    title: String(localized: "Light Mode Theme"),
                    selectedThemeName: settings.selectedLightThemeName,
                    action: selectLightTheme
                )

                Toggle(String(localized: "Enable Vibrancy (Glass Effect)"), isOn: $settings.vibrancyEnabled)
            } header: {
                Text(String(localized: "Theme & Style"))
            }

            Section {
                Picker(String(localized: "Font Family"), selection: $settings.fontName) {
                    ForEach(settings.availableFonts, id: \.self) { font in
                        Text(font).tag(font)
                    }
                }

                HStack {
                    Text(String(localized: "Font Size"))
                    Slider(value: $settings.fontSize, in: 9...24, step: 1)
                    Text("\(Int(settings.fontSize))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .trailing)
                }
            } header: {
                Text(String(localized: "Typography"))
            }
        }
        .formStyle(.grouped)
    }

    private func selectDarkTheme() {
        activeThemeTarget = .dark
    }

    private func selectLightTheme() {
        activeThemeTarget = .light
    }
}

private struct ThemePickerRow: View {
    let title: String
    let selectedThemeName: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 6) {
                    Text(selectedThemeName)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
