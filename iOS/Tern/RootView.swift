import SwiftUI
import TernKit
import TernTerminal

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @State private var showKeys = false
    @State private var showSettings = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(showKeys: $showKeys, showSettings: $showSettings)
        } detail: {
            WorkspaceView(columns: $columns)
        }
        .sheet(item: $model.editingHost) { host in
            HostEditorView(host: host)
        }
        .sheet(isPresented: $showKeys) { KeysView() }
        #if DEBUG
        .task { DemoMode.present(showKeys: &showKeys, showSettings: &showSettings) }
        #endif
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $model.showHostPicker) { HostPickerView() }
        .sheet(item: $model.browsingFiles) { target in FileBrowserView(target: target) }
        // While the file browser is up, it shows these prompts itself (a sheet can't present over a sheet).
        .sheet(item: Binding(get: { model.browsingFiles == nil ? model.passwordPrompts.first : nil }, set: { _ in })) { prompt in
            PasswordPromptView(prompt: prompt)
        }
        .alert(item: Binding(get: { model.browsingFiles == nil ? model.hostKeyPrompts.first : nil }, set: { _ in })) { prompt in
            Self.hostKeyAlert(prompt)
        }
        .alert("Error", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    static func hostKeyAlert(_ prompt: HostKeyPrompt) -> Alert {
        let c = prompt.challenge
        let keyType = c.keyLine.split(separator: " ").first.map(String.init) ?? "key"
        switch prompt.verdict {
        case .changed:
            return Alert(
                title: Text("⚠️ Host key changed"),
                message: Text("\(c.host):\(String(c.port)) presented a different \(keyType) key.\n\n\(c.fingerprint)\n\nThis could mean someone is intercepting the connection. Only continue if you know the server was rebuilt."),
                primaryButton: .destructive(Text("Trust new key")) { prompt.resolve(true) },
                secondaryButton: .cancel(Text("Disconnect")) { prompt.resolve(false) })
        default:
            return Alert(
                title: Text("New host"),
                message: Text("First connection to \(c.host):\(String(c.port)).\n\n\(keyType)\n\(c.fingerprint)\n\nCheck this matches the server before trusting it."),
                primaryButton: .default(Text("Trust")) { prompt.resolve(true) },
                secondaryButton: .cancel(Text("Cancel")) { prompt.resolve(false) })
        }
    }
}

struct PasswordPromptView: View {
    let prompt: PasswordPrompt
    @State private var password = ""
    @State private var save = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focused)
                        .onSubmit(submit)
                    Toggle("Save in iCloud Keychain", isOn: $save)
                } header: {
                    Text(prompt.host.address)
                } footer: {
                    if prompt.attempt > 1 { Text("That didn't work — try again.").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { prompt.resolve(nil, false) } }
                ToolbarItem(placement: .confirmationAction) { Button("Log In", action: submit).disabled(password.isEmpty) }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
        .interactiveDismissDisabled()
    }

    private func submit() {
        guard !password.isEmpty else { return }
        prompt.resolve(password, save)
    }
}
