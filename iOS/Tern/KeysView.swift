import SwiftUI
import TernKit
import UniformTypeIdentifiers

struct KeysView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showGenerate = false
    @State private var showImport = false

    var body: some View {
        NavigationStack {
            List {
                if model.keys.isEmpty {
                    ContentUnavailableView("No keys", systemImage: "key",
                                           description: Text("Generate a key, or import one you already use."))
                }
                ForEach(model.keys) { key in
                    NavigationLink { KeyDetailView(key: key) } label: { KeyRow(key: key) }
                }
                Section {
                } footer: {
                    Text("Keys marked with a cloud are stored in iCloud Keychain, which is end-to-end encrypted: they appear on all your devices signed in to the same Apple Account, and Apple can't read them. Secure Enclave keys never leave this device.")
                }
            }
            .navigationTitle("Keys")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { model.reloadKeys() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { showGenerate = true } label: { Label("Generate New Key", systemImage: "sparkles") }
                        Button { showImport = true } label: { Label("Import Private Key", systemImage: "square.and.arrow.down") }
                    } label: { Label("Add", systemImage: "plus") }
                }
            }
            .sheet(isPresented: $showGenerate) { GenerateKeyView() }
            .sheet(isPresented: $showImport) { ImportKeyView() }
        }
    }
}

private struct KeyRow: View {
    let key: StoredKey

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: key.synced ? "icloud" : "lock.iphone")
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(key.name)
                Text(key.algorithm.displayName).font(.caption).foregroundStyle(.secondary)
                Text(key.fingerprint).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

struct KeyDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let key: StoredKey
    @State private var name: String = ""
    @State private var confirmDelete = false
    @State private var exportedPEM: String?
    @State private var confirmExport = false

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit { if !name.isEmpty { model.renameKey(key, to: name) } }
            }
            Section {
                Text(key.publicKeyLine)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                Button { UIPasteboard.general.string = key.publicKeyLine } label: { Label("Copy Public Key", systemImage: "doc.on.doc") }
                ShareLink(item: key.publicKeyLine) { Label("Share Public Key", systemImage: "square.and.arrow.up") }
            } header: {
                Text("Public key")
            } footer: {
                Text("Add this line to ~/.ssh/authorized_keys on the server.")
            }
            Section("Details") {
                LabeledContent("Type", value: key.algorithm.displayName)
                LabeledContent("Fingerprint") { Text(key.fingerprint).font(.caption.monospaced()).textSelection(.enabled) }
                LabeledContent("Storage", value: key.synced ? "iCloud Keychain" : "This device only")
                LabeledContent("Created", value: key.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
            if key.algorithm.isExportable {
                Section {
                    if let pem = exportedPEM {
                        ShareLink(item: pem) { Label("Share Private Key", systemImage: "exclamationmark.lock") }
                    } else {
                        Button("Export Private Key…") { confirmExport = true }
                    }
                } footer: {
                    Text("Exports an unencrypted OpenSSH private key — for example to move it to the Android app. Anyone with this file can log in as you.")
                }
            }
            Section {
                Button("Delete Key", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(key.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { name = key.name }
        .confirmationDialog("Export the private key unencrypted?", isPresented: $confirmExport, titleVisibility: .visible) {
            Button("Export") {
                exportedPEM = try? OpenSSHKeyFormat.serialize(KeychainKeyStore.keyPair(for: key.id))
            }
        }
        .confirmationDialog(key.synced ? "Delete this key from all your devices?" : "Delete this key?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.deleteKey(key)
                dismiss()
            }
        } message: {
            Text("Hosts using it will no longer be able to log in with it. This can't be undone.")
        }
    }
}

/// Generates a key. Also used from the host editor, which passes `onAdded` to select the new key.
struct GenerateKeyView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    private let onAdded: ((StoredKey) -> Void)?

    init(onAdded: ((StoredKey) -> Void)? = nil) { self.onAdded = onAdded }
    @State private var name = "Tern Ed25519"
    @State private var algorithm: KeyAlgorithm = .ed25519

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Picker("Type", selection: $algorithm) {
                    ForEach(KeyAlgorithm.generatable) { Text($0.displayName).tag($0) }
                }
                Section {
                } footer: {
                    Text(algorithm.isExportable
                         ? "Stored in iCloud Keychain and available on all your devices. Ed25519 is recommended."
                         : "Created inside this device's Secure Enclave. It can never be copied or exported, and won't sync.")
                }
            }
            .navigationTitle("New Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Generate") {
                        do {
                            let pair = try SSHKeyPair.generate(algorithm, comment: "tern@\(UIDevice.current.name)")
                            if let stored = model.addKey(pair, name: name.isEmpty ? algorithm.displayName : name) {
                                onAdded?(stored)
                            }
                            dismiss()
                        } catch {
                            model.errorMessage = error.localizedDescription
                        }
                    }
                }
            }
            .onChange(of: algorithm) { _, alg in name = "Tern \(alg.displayName)" }
        }
    }
}

/// Imports an OpenSSH private key, pasted into the text box or read from a file. Also used from
/// the host editor, which passes `onAdded` to select the imported key.
struct ImportKeyView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    private let onAdded: ((StoredKey) -> Void)?

    init(onAdded: ((StoredKey) -> Void)? = nil) { self.onAdded = onAdded }
    @State private var name = ""
    @State private var text = ""
    @State private var passphrase = ""
    @State private var error: String?
    @State private var showFiles = false

    private var needsPassphrase: Bool { OpenSSHKeyFormat.isEncrypted(text) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Section {
                    TextEditor(text: $text)
                        .font(.caption.monospaced())
                        .frame(minHeight: 180)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button { if let s = UIPasteboard.general.string { text = s } } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    Button { showFiles = true } label: { Label("Choose File…", systemImage: "folder") }
                } header: {
                    Text("OpenSSH private key")
                } footer: {
                    if let error, !needsPassphrase { Text(error).foregroundStyle(.red) } else {
                        Text("Paste the contents of e.g. ~/.ssh/id_ed25519. Ed25519 and ECDSA keys are supported, with or without a passphrase.")
                    }
                }
                if needsPassphrase {
                    Section {
                        SecureField("Passphrase", text: $passphrase)
                            .textContentType(.password)
                            .onSubmit(importKey)
                    } header: {
                        Text("Passphrase")
                    } footer: {
                        if let error { Text(error).foregroundStyle(.red) } else {
                            Text("This key is protected with a passphrase. It's used once to unlock the key, which is then kept in your Keychain; the passphrase isn't stored.")
                        }
                    }
                }
            }
            .navigationTitle("Import Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import", action: importKey).disabled(text.isEmpty || (needsPassphrase && passphrase.isEmpty))
                }
            }
            #if DEBUG
            .task {
                if let path = DemoMode.env["TERN_DEMO_IMPORT"], let pem = try? String(contentsOfFile: path, encoding: .utf8) {
                    name = "MacBook (passphrase)"
                    text = pem
                    passphrase = "demo passphrase"
                }
            }
            #endif
            .onChange(of: text) { _, _ in error = nil }
            .onChange(of: passphrase) { _, _ in error = nil }
            .fileImporter(isPresented: $showFiles, allowedContentTypes: [.data, .text]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let s = try? String(contentsOf: url, encoding: .utf8) {
                    text = s
                    if name.isEmpty { name = url.lastPathComponent }
                }
            }
        }
    }

    private func importKey() {
        do {
            let pair = try OpenSSHKeyFormat.parse(text, passphrase: needsPassphrase ? passphrase : nil)
            let label = name.isEmpty ? (pair.comment.isEmpty ? "Imported \(pair.algorithm.displayName)" : pair.comment) : name
            if let stored = model.addKey(pair, name: label) {
                onAdded?(stored)
            }
            text = "" // don't keep the secret around in view state
            passphrase = ""
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
