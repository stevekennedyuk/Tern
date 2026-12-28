import SwiftUI
import TernKit
import TernTerminal

struct HostEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var host: HostProfile
    @State private var password = ""
    @State private var portText = ""
    @State private var showGenerateKey = false
    @State private var showImportKey = false

    private var isNew: Bool { !model.hosts.value.contains { $0.id == host.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Name") {
                        TextField("Optional", text: $host.name)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Host") {
                        TextField("Host name or IP", text: $host.hostname)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Port") {
                        TextField("22", text: $portText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("User") {
                        TextField("User name", text: $host.username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section {
                    Picker("Method", selection: $host.authMethod) {
                        Text("SSH key").tag(HostProfile.AuthMethod.key)
                        Text("Password").tag(HostProfile.AuthMethod.password)
                    }
                    .pickerStyle(.segmented)

                    if host.authMethod == .key {
                        if !model.keys.isEmpty {
                            Picker("Key", selection: $host.keyID) {
                                Text("None").tag(UUID?.none)
                                ForEach(model.keys) { key in
                                    Label(key.name, systemImage: key.synced ? "icloud" : "lock.iphone").tag(Optional(key.id))
                                }
                            }
                        }
                        Button { showGenerateKey = true } label: {
                            Label("Generate New Key…", systemImage: "sparkles")
                        }
                        Button { showImportKey = true } label: {
                            Label("Import Existing Key…", systemImage: "square.and.arrow.down")
                        }
                    } else {
                        SecureField("Password (leave blank to be asked)", text: $password)
                            .textContentType(.password)
                    }
                } header: {
                    Text("Authentication")
                } footer: {
                    if host.authMethod == .key {
                        Text("Import a key you already use by pasting it (for example the contents of ~/.ssh/id_ed25519) or choosing the file. Ed25519 and ECDSA keys are supported, including passphrase-protected ones.")
                    }
                }

                Section {
                    Toggle("Verbose connection log", isOn: Binding(
                        get: { host.isVerbose },
                        set: { host.verboseLog = $0 ? true : nil }))
                } header: {
                    Text("Connection")
                } footer: {
                    Text("Shows each step of connecting in the terminal, like ssh -v: the server's version and algorithms, its host key, and each login attempt. Useful when a connection fails. Passwords and keys are never shown, and the log isn't saved or sent anywhere.")
                }

                Section {
                    TextField("Startup command, e.g. tmux new -A -s main", text: Binding(
                        get: { host.startupCommand ?? "" },
                        set: { host.startupCommand = $0.isEmpty ? nil : $0 }))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Picker("Theme", selection: $host.themeID) {
                        Text("App default").tag(String?.none)
                        ForEach(TerminalTheme.all) { Text($0.name).tag(Optional($0.id)) }
                    }
                } header: {
                    Text("Session")
                } footer: {
                    Text("Hosts, saved passwords and keys sync to your other devices through iCloud Keychain, which is end-to-end encrypted.")
                }
            }
            .navigationTitle(isNew ? "New Host" : "Edit Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(!candidate.isValid) }
            }
            .sheet(isPresented: $showGenerateKey) {
                GenerateKeyView { host.keyID = $0.id }
            }
            .sheet(isPresented: $showImportKey) {
                ImportKeyView { host.keyID = $0.id }
            }
            #if DEBUG
            .task { if DemoMode.screen == "import" { showImportKey = true } }
            #endif
            .onAppear {
                portText = String(host.port)
                if host.authMethod == .key, host.keyID == nil { host.keyID = model.keys.first?.id }
                password = PasswordVault.password(for: host.id) ?? ""
            }
        }
    }

    private var candidate: HostProfile {
        var h = host
        h.hostname = h.hostname.trimmingCharacters(in: .whitespaces)
        h.username = h.username.trimmingCharacters(in: .whitespaces)
        h.port = Int(portText) ?? 0
        return h
    }

    private func save() {
        let h = candidate
        model.save(h)
        if h.authMethod == .password {
            PasswordVault.set(password.isEmpty ? nil : password, for: h.id)
        } else {
            PasswordVault.set(nil, for: h.id)
        }
        dismiss()
    }
}
