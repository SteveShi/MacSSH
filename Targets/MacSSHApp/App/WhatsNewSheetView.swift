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

                Text(String(localized: "What's New in MacSSH 2.5"))
                    .font(.title2.bold())

                Text(String(localized: "Redesigned native sidebar Settings with instant search, and persistent terminal history that works seamlessly with macsshd."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }

            // Feature Highlights
            VStack(alignment: .leading, spacing: 18) {
                featureRow(
                    icon: "sidebar.left",
                    iconColor: .blue,
                    title: String(localized: "Native Sidebar Settings & Instant Search"),
                    subtitle: String(localized: "Rebuilt preferences with a macOS System Settings sidebar, colorful category icons, and instant bilingual keyword filtering.")
                )

                featureRow(
                    icon: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                    iconColor: .orange,
                    title: String(localized: "Persistent History with Background Daemon"),
                    subtitle: String(localized: "Load Previous Terminal History now works alongside Keep Local Sessions Alive—surviving reboots and daemon restarts without duplicate replay.")
                )

                featureRow(
                    icon: "sparkles.rectangle.stack",
                    iconColor: .green,
                    title: String(localized: "Cleaner, Self-Explanatory Controls"),
                    subtitle: String(localized: "Streamlined preference panes with concise labels, generous window sizing, and zero clutter across all seven sections.")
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
