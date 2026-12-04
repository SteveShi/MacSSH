import SwiftUI
import MactermKit

enum InspectorTarget {
    case ssh(SessionTab)
    case local(LocalTerminalTab)

    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }
}

struct InspectorContentView: View {
    let target: InspectorTarget
    let settings: AppSettings
    @Bindable var appModel: AppModel
    @Binding var selectedTab: InspectorTab
    @Namespace private var segmentNamespace

    init(tab: SessionTab, settings: AppSettings, appModel: AppModel) {
        self.target = .ssh(tab)
        self.settings = settings
        self.appModel = appModel
        self._selectedTab = Binding(
            get: { tab.inspectorTab },
            set: { tab.inspectorTab = $0 }
        )
    }

    init(localTab: LocalTerminalTab, settings: AppSettings, appModel: AppModel) {
        self.target = .local(localTab)
        self.settings = settings
        self.appModel = appModel
        self._selectedTab = Binding(
            get: { localTab.inspectorTab },
            set: { localTab.inspectorTab = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Pure Icon Segmented Pill for Inspector (Berth InspectorRail Parity)
            HStack(spacing: 2) {
                ForEach(InspectorTab.allCases) { item in
                    let isCurrentSelected = selectedTab == item
                    let isDisabled = target.isLocal && item != .snippets

                    Button {
                        guard !isDisabled else { return }
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            selectedTab = item
                        }
                    } label: {
                        Image(systemName: iconName(for: item))
                            .font(.system(size: 12, weight: isCurrentSelected ? .medium : .regular))
                            .foregroundStyle(isCurrentSelected ? Color.primary : (isDisabled ? Color.secondary.opacity(0.3) : Color.secondary))
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background {
                                if isCurrentSelected {
                                    RaisedCapsule()
                                        .matchedGeometryEffect(id: "rail-segment", in: segmentNamespace)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDisabled)
                    .help(isDisabled ? String(localized: "Available for Remote SSH Only") : item.title)
                }
            }
            .padding(3)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.05))
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()
                .opacity(0.3)

            switch selectedTab {
            case .sftp:
                if case .ssh(let tab) = target {
                    SFTPPanelView(model: tab.terminalModel.sftpViewModel, settings: settings)
                } else {
                    snippetsView
                }
            case .monitor:
                if case .ssh(let tab) = target {
                    SystemInfoPanelView(
                        connection: tab.connection,
                        metrics: tab.terminalModel.metrics,
                        status: tab.terminalModel.status,
                        lastErrorMessage: tab.terminalModel.lastErrorMessage,
                        onRefresh: {
                            tab.terminalModel.forceRefreshMetrics()
                        }
                    )
                } else {
                    snippetsView
                }
            case .snippets:
                snippetsView
            }
        }
    }

    @ViewBuilder
    private var snippetsView: some View {
        SnippetsInspectorView(appModel: appModel) { snippet, autoExecute in
            let targetSurface: GhosttySurfaceView?
            switch target {
            case .ssh(let tab):
                targetSurface = tab.activeSurface
            case .local(let tab):
                targetSurface = tab.activeSurface
            }
            guard let surface = targetSurface else {
                ToastManager.shared.show(String(localized: "Connect to a terminal first"), preset: .warning, duration: 2.0)
                return
            }
            guard !surface.isReadOnly else {
                ToastManager.shared.show(String(localized: "Terminal is in read-only mode"), preset: .warning, duration: 2.0)
                return
            }
            if autoExecute {
                surface.writeText("\(snippet.command)\n")
            } else {
                // Use bracketed paste for "Insert" so multi-line snippets are inserted without auto-executing prior lines.
                surface.pasteText(snippet.command)
            }
        }
    }

    private func iconName(for tab: InspectorTab) -> String {
        switch tab {
        case .sftp: return "folder"
        case .monitor: return "chart.bar"
        case .snippets: return "curlybraces"
        }
    }
}
