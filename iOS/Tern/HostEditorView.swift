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
    @State private var editingForward: PortForward?

    private var isNew: Bool { !model.hosts.value.contains { $0.id == host.id } }

    /// Hosts this one can connect through: any other saved host that connects directly.
    private var jumpCandidates: [HostProfile] {
        model.hosts.value
            .filter { $0.id != host.id && $0.jumpHostID == nil }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Hosts that connect through this one. A jump host connects directly, so this host can't
    /// pick a jump host of its own while any do.
    private var hostsUsingThisAsJump: [HostProfile] {
        model.hosts.value.filter { $0.jumpHostID == host.id && $0.id != host.id }
    }

    static func keepAliveLabel(_ seconds: Int) -> String {
        switch seconds {
        case 0: return "Off"
        case 60: return "Every minute"
        case let s where s % 60 == 0: return "Every \(s / 60) minutes"
        default: return "Every \(seconds) seconds"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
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
                    Picker("Keep-alive", selection: Binding(
                        get: { host.effectiveKeepAliveSeconds },
                        set: { host.keepAliveSeconds = $0 == HostProfile.defaultKeepAliveSeconds ? nil : $0 })) {
                        ForEach(HostProfile.keepAliveChoices, id: \.self) { Text(Self.keepAliveLabel($0)).tag($0) }
                    }
                    if hostsUsingThisAsJump.isEmpty {
                        Picker("Jump host", selection: $host.jumpHostID) {
                            Text("None").tag(UUID?.none)
                            ForEach(jumpCandidates) { Text($0.displayName).tag(Optional($0.id)) }
                        }
                    } else {
                        LabeledContent("Jump host", value: "None")
                    }
                    Toggle("Verbose connection log", isOn: Binding(
                        get: { host.isVerbose },
                        set: { host.verboseLog = $0 ? true : nil }))
                } header: {
                    Text("Connection").id("connection")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Keep-alive checks a quiet connection so firewalls don't drop it, and closes the session if the server stops answering three checks in a row.")
                        if hostsUsingThisAsJump.isEmpty {
                            Text("A jump host is another saved server that Tern logs in to first and connects through, like ssh -J. Its own key and host key check apply.")
                        } else {
                            Text("\(hostsUsingThisAsJump.map(\.displayName).formatted(.list(type: .and))) connect through this host, so it connects directly.")
                        }
                        Text("The verbose log shows each step of connecting in the terminal, like ssh -v. Passwords and keys are never shown, and the log isn't saved or sent anywhere.")
                    }
                }

                Section {
                    ForEach(host.portForwards) { forward in
                        Button { editingForward = forward } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(forward.summary).font(.callout.monospaced()).foregroundStyle(.primary)
                                    if let problem = forward.problem(among: host.portForwards) {
                                        Text(problem).font(.caption).foregroundStyle(.red)
                                    }
                                }
                                Spacer()
                                if !forward.isEnabled { Text("Off").foregroundStyle(.secondary) }
                            }
                        }
                        .tint(.primary)
                    }
                    .onDelete { offsets in
                        host.forwards?.remove(atOffsets: offsets)
                        if host.forwards?.isEmpty == true { host.forwards = nil }
                    }
                    if host.portForwards.count < PortForward.maximumPerHost {
                        Button {
                            editingForward = PortForward(localPort: 8080, remotePort: 80)
                        } label: {
                            Label("Add Port Forward", systemImage: "plus")
                        }
                    }
                } header: {
                    Text("Port Forwarding")
                } footer: {
                    Text("While a session to this host is open, Tern listens on localhost on this device and sends each connection on through the server, like ssh -L. Only apps on this device can use it, and only while Tern is open: iOS pauses Tern soon after you switch away. On iPad, keep Tern beside the app using it.")
                }
                .id("forwarding")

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
            #if DEBUG
            .task {
                if DemoMode.screen == "host-advanced" {
                    try? await Task.sleep(for: .seconds(1))
                    withAnimation { scroller.scrollTo("connection", anchor: .top) }
                }
            }
            #endif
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
            .sheet(item: $editingForward) { forward in
                PortForwardEditor(forward: forward, others: host.portForwards) { saved in
                    var list = host.portForwards
                    if let i = list.firstIndex(where: { $0.id == saved.id }) { list[i] = saved } else { list.append(saved) }
                    host.forwards = list
                }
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

/// Adds or edits one port forward. Only offers what makes sense: a local port of 1024–65535
/// on localhost, and a valid remote host and port, with common services one tap away.
struct PortForwardEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var forward: PortForward
    let others: [PortForward]
    let onSave: (PortForward) -> Void

    @State private var remotePortText = ""
    @State private var localPortText = ""

    private var isNew: Bool { !others.contains { $0.id == forward.id } }

    private var candidate: PortForward {
        var f = forward
        f.remoteHost = f.remoteHost.trimmingCharacters(in: .whitespaces)
        f.remotePort = Int(remotePortText) ?? 0
        f.localPort = Int(localPortText) ?? 0
        return f
    }

    private var problem: String? {
        candidate.problem(among: others.filter { $0.id != forward.id } + [candidate])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Menu {
                        ForEach(PortForward.presets, id: \.self) { preset in
                            Button("\(preset.name) (\(preset.port))") {
                                remotePortText = String(preset.port)
                                localPortText = String(PortForward.suggestedLocalPort(for: preset.port))
                            }
                        }
                    } label: {
                        Label("Common Services", systemImage: "list.bullet")
                    }
                }

                Section {
                    LabeledContent("Host") {
                        TextField("localhost", text: $forward.remoteHost)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Port") {
                        TextField("80", text: $remotePortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                } header: {
                    Text("Destination, as seen from the server")
                } footer: {
                    Text("localhost means the server itself. You can also enter another machine the server can reach, such as db.internal.")
                }

                Section {
                    LabeledContent("Local port") {
                        TextField("8080", text: $localPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Toggle("Enabled", isOn: $forward.isEnabled)
                } header: {
                    Text("On this device")
                } footer: {
                    Text("While connected, open localhost:\(localPortText.isEmpty ? "port" : localPortText) on this device, for example in Safari. Local ports run from \(PortForward.localPortRange.lowerBound) to \(PortForward.localPortRange.upperBound).")
                }

                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(isNew ? "New Port Forward" : "Port Forward")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(candidate)
                        dismiss()
                    }
                    .disabled(problem != nil)
                }
            }
            .onAppear {
                remotePortText = String(forward.remotePort)
                localPortText = String(forward.localPort)
            }
        }
    }
}
