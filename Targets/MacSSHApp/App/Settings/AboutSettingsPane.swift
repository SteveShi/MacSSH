import SwiftUI

struct AboutSettingsPane: View {
    private var versionString: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    private var buildString: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 72, height: 72)

            VStack(spacing: 4) {
                Text(String(localized: "MacSSH"))
                    .font(.title2.bold())
                Text(String(localized: "Version \(versionString) (\(buildString))"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Divider()
                .frame(maxWidth: 260)

            Text(String(localized: "© 2026 Steve"))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
