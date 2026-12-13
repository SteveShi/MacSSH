import SwiftUI
import UniformTypeIdentifiers

struct DataSettingsPane: View {
    let model: AppModel

    @State private var pendingImportURL: URL?
    @State private var showImportDialog = false
    @State private var importErrorMessage: String?

    var body: some View {
        Form {
            Section {
                Button(action: exportConnections) {
                    Label(String(localized: "Export Connections..."), systemImage: "square.and.arrow.up")
                }

                Button(action: importConnections) {
                    Label(String(localized: "Import Connections..."), systemImage: "square.and.arrow.down")
                }
            } header: {
                Text(String(localized: "Backup & Restore"))
            }
        }
        .formStyle(.grouped)
        .alert(
            String(localized: "Import Failed"),
            isPresented: Binding(
                get: { importErrorMessage != nil },
                set: { if !$0 { importErrorMessage = nil } }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) {
                importErrorMessage = nil
            }
        } message: {
            Text(importErrorMessage ?? "")
        }
        .confirmationDialog(
            String(localized: "Import Connections"),
            isPresented: $showImportDialog,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Merge (Recommended)")) {
                confirmImport(mode: .merge)
            }
            Button(String(localized: "Replace All"), role: .destructive) {
                confirmImport(mode: .replace)
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingImportURL = nil
            }
        } message: {
            Text(String(localized: "Choose how to import connections. 'Merge' will add new connections from the file, while 'Replace All' will remove all existing data first."))
        }
    }

    private func exportConnections() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "connections.json"
        panel.title = String(localized: "Export Connections")
        if panel.runModal() == .OK, let url = panel.url {
            if model.exportConnections(to: url) {
                ToastManager.shared.show(String(localized: "Connections exported"), preset: .done, duration: 2.0)
            } else {
                ToastManager.shared.show(String(localized: "Failed to export connections"), preset: .error, duration: 3.0)
            }
        }
    }

    private func importConnections() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.title = String(localized: "Import Connections")
        if panel.runModal() == .OK, let url = panel.url {
            pendingImportURL = url
            showImportDialog = true
        }
    }

    private func confirmImport(mode: ImportMode) {
        guard let url = pendingImportURL else { return }
        if !model.importConnections(from: url, mode: mode) {
            importErrorMessage = String(localized: "The selected file could not be read or is not a valid MacSSH connections JSON file.")
        }
        pendingImportURL = nil
    }
}
