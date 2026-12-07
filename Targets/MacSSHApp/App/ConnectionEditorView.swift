import SwiftUI
import SSH2Kit

struct ConnectionEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SSHConnection
    @State private var portText: String
    @State private var password: String = ""
    @State private var didLoadPassword: Bool = false
    @State private var showingThemePicker: Bool = false
    let onSave: (SSHConnection) -> Void

    init(connection: SSHConnection?, onSave: @escaping (SSHConnection) -> Void) {
        let base = connection ?? SSHConnection(name: "", host: "", port: 22, username: "")
        _draft = State(initialValue: base)
        _portText = State(initialValue: String(base.port))
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: "tag.fill")
                            .foregroundStyle(.blue)
                            .frame(width: 20)
                        TextField(String(localized: "Name"), text: $draft.name)
                    }
                } header: {
                    Text(String(localized: "General Information"))
                } footer: {
                    Text(String(localized: "How this connection appears in your sidebar."))
                }

                Section {
                    HStack {
                        Image(systemName: "server.rack")
                            .foregroundStyle(.blue)
                            .frame(width: 20)
                        TextField(String(localized: "Hostname or IP"), text: $draft.host)
                    }
                    
                    HStack {
                        Image(systemName: "number")
                            .foregroundStyle(.blue)
                            .frame(width: 20)
                        TextField(String(localized: "Port"), text: $portText)
                            .frame(width: 80)
                            .onChange(of: portText) { _, newValue in
                                let digits = newValue.filter(\.isNumber)
                                if digits != newValue {
                                    portText = digits
                                }
                                draft.port = Int(digits) ?? 0
                            }
                    }
                } header: {
                    Text(String(localized: "Server Address"))
                } footer: {
                    Text(String(localized: "The remote address and SSH port (default is 22)."))
                }

                Section {
                    HStack {
                        Image(systemName: "person.fill")
                            .foregroundStyle(.blue)
                            .frame(width: 20)
                        TextField(String(localized: "User"), text: $draft.username)
                    }
                } header: {
                    Text(String(localized: "User Account"))
                } footer: {
                    Text(String(localized: "The username used to log in to the remote server."))
                }

                Section {
                    Toggle(String(localized: "Use Public Key"), isOn: $draft.usePublicKey)
                    
                    if draft.usePublicKey {
                        HStack {
                            Image(systemName: "key.fill")
                                .foregroundStyle(.blue)
                                .frame(width: 20)
                            Text(draft.keyPath ?? String(localized: "Select key..."))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            
                            Spacer()
                            
                            Button(String(localized: "Browse")) {
                                let panel = NSOpenPanel()
                                panel.allowsMultipleSelection = false
                                panel.canChooseDirectories = false
                                panel.canChooseFiles = true
                                if panel.runModal() == .OK {
                                    draft.keyPath = panel.url?.path
                                }
                            }
                        }
                    } else {
                        HStack {
                            Image(systemName: "key.fill")
                                .foregroundStyle(.blue)
                                .frame(width: 20)
                            SecureField(String(localized: "Password"), text: $password)
                        }
                    }
                } header: {
                    Text(String(localized: "Authentication"))
                }

                Section {
                    HStack {
                        Image(systemName: "paintpalette.fill")
                            .foregroundStyle(.purple)
                            .frame(width: 20)
                        Text(String(localized: "Terminal Theme"))
                        Spacer()
                        Button {
                            showingThemePicker = true
                        } label: {
                            HStack(spacing: 6) {
                                Text(draft.themeName?.isEmpty == false ? draft.themeName! : String(localized: "Use Global Theme"))
                                    .foregroundStyle(draft.themeName?.isEmpty == false ? .primary : .secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if draft.themeName != nil {
                        Button(role: .destructive) {
                            draft.themeName = nil
                        } label: {
                            Text(String(localized: "Reset to Global Theme"))
                                .font(.caption)
                        }
                    }
                } header: {
                    Text(String(localized: "Appearance & Theme"))
                } footer: {
                    Text(String(localized: "Optionally assign a distinctive color scheme for this host (e.g. Red/Alert for Production)."))
                }
            }
            .formStyle(.grouped)
            .onAppear {
                if !didLoadPassword {
                    didLoadPassword = true
                    password = KeychainStore.loadPassword(account: draft.keychainAccount) ?? ""
                }
            }
            .sheet(isPresented: $showingThemePicker) {
                ThemePickerView(
                    selectedThemeName: Binding(
                        get: { draft.themeName ?? "" },
                        set: { draft.themeName = $0 }
                    ),
                    showAppliedToast: false
                )
            }
            .navigationTitle(String(localized: "Connection Settings"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save")) {
                        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
                        draft.username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
                        if draft.usePublicKey {
                            KeychainStore.deletePassword(account: draft.keychainAccount)
                        } else if password.isEmpty {
                            // Empty password field = user cleared it → remove stored password.
                            KeychainStore.deletePassword(account: draft.keychainAccount)
                        } else if !KeychainStore.savePassword(password, account: draft.keychainAccount) {
                            ToastManager.shared.show(String(localized: "Failed to save password to Keychain"), preset: .error, duration: 3.0)
                        }
                        onSave(draft)
                        ToastManager.shared.show(String(localized: "Connection saved"), message: draft.displayName, preset: .done)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        !AppModel.isValidHost(draft.host.trimmingCharacters(in: .whitespacesAndNewlines)) ||
                        !AppModel.isValidUsername(draft.username.trimmingCharacters(in: .whitespacesAndNewlines)) ||
                        !(1...65535).contains(draft.port)
                    )
                }
            }
        }
    }
}
