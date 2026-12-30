import SwiftUI

struct WhatsNewSheetView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 24) {
            // Header
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                    .padding(.top, 8)

                Text(String(localized: "What's New in MacSSH 2.6"))
                    .font(.title2.bold())

                Text(String(localized: "Cursor-following Liquid Glass command autocomplete for local & SSH terminals, plus instant Finder right-click integration."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }

            // Feature Highlights
            VStack(alignment: .leading, spacing: 18) {
                featureRow(
                    icon: "text.badge.checkmark",
                    iconColor: .blue,
                    title: String(localized: "Cursor-Following Command Autocomplete"),
                    subtitle: String(localized: "Native Liquid Glass suggestions powered by 700+ offline CLI specs, shell history, snippets, Git/Docker context, and live remote SFTP paths.")
                )

                featureRow(
                    icon: "arrow.triangle.2.circlepath.circle",
                    iconColor: .green,
                    title: String(localized: "Updatable Offline Spec Database"),
                    subtitle: String(localized: "Toggle autocomplete or local shell hooks anytime and refresh the offline command database with one click in Settings → Terminal.")
                )

                featureRow(
                    icon: "folder.badge.plus",
                    iconColor: .orange,
                    title: String(localized: "Open in MacSSH from Finder"),
                    subtitle: String(localized: "Launch a local terminal directly at any folder from Finder's right-click menu, macOS Services, or by dropping folders onto the Dock icon.")
                )
            }
            .padding(.horizontal, 16)

            Spacer()

            // Continue Button
            Button {
                dismiss()
            } label: {
                Text(String(localized: "Get Started"))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: [])
        }
        .padding(24)
        .frame(width: 480, height: 460)
    }

    private func featureRow(icon: String, iconColor: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(iconColor)
                .frame(width: 32, height: 32)
                .background(iconColor.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))

                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
