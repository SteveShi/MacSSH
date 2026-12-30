import SwiftUI

// MARK: - Sidebar Selection Capsule (content layer, never glass)

private struct SidebarSelectionCapsule: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            Capsule()
                .fill(Color.white.opacity(0.12))
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.22), .white.opacity(0.04)],
                            startPoint: .top, endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
                )
        } else {
            Capsule()
                .fill(Color.white)
                .shadow(color: Color.black.opacity(0.08), radius: 2, x: 0, y: 1)
        }
    }
}

// MARK: - Sidebar Host & Local Tab Rows

struct BerthHostRow: View {
    let connection: SSHConnection
    let isSelected: Bool
    var isConnected: Bool = false
    var programStatusStore: TerminalProgramStatusStore? = nil
    var onSelect: () -> Void
    var onDoubleClick: (() -> Void)? = nil
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 20)

            RoundedRectangle(cornerRadius: 1.5)
                .fill(isConnected ? Color.green : Color.gray.opacity(0.3))
                .frame(width: 3, height: 26)
                .shadow(color: isConnected ? Color.green.opacity(0.6) : .clear, radius: 3)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(connection.name)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text("\(connection.username)@\(connection.host)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if let store = programStatusStore {
                ProgramStatusBadgeView(store: store)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background {
            if isSelected {
                SidebarSelectionCapsule()
            } else if hovering {
                Capsule().fill(Color.primary.opacity(0.05))
            }
        }
        .foregroundStyle(isSelected ? .primary : .secondary)
        .contentShape(Capsule())
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) {
            onSelect()
            onDoubleClick?()
        }
        .onTapGesture(count: 1) { onSelect() }
    }
}

struct BerthLocalTabRow: View {
    let tab: LocalTerminalTab
    let isSelected: Bool
    let canClose: Bool
    var onSelect: () -> Void
    var onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 20)

            RoundedRectangle(cornerRadius: 1.5)
                .fill(
                    tab.isTerminalActive
                        ? Color.green.opacity(0.8)
                        : ((tab.exitCode ?? 0) != 0 ? Color.red.opacity(0.75) : Color.gray.opacity(0.35))
                )
                .frame(width: 3, height: 26)

            Text(tab.name)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)

            Spacer()

            ProgramStatusBadgeView(store: tab.programStatusStore)

            if hovering && canClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background {
            if isSelected {
                SidebarSelectionCapsule()
            } else if hovering {
                Capsule().fill(Color.primary.opacity(0.05))
            }
        }
        .foregroundStyle(isSelected ? .primary : .secondary)
        .contentShape(Capsule())
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture { onSelect() }
    }
}
