import SwiftUI

struct SFTPSettingsPane: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Toggle(String(localized: "Show hidden files"), isOn: $settings.showHiddenFiles)
                Toggle(String(localized: "Overwrite existing files"), isOn: $settings.overwriteExistingFiles)
            } header: {
                Text(String(localized: "Transfers"))
            }
        }
        .formStyle(.grouped)
    }
}
