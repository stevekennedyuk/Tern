import SwiftUI
import TernKit
import TernTerminal

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showAbout = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    ForEach(TerminalTheme.all) { theme in
                        Button { model.themeID = theme.id } label: {
                            HStack {
                                ThemeSwatch(theme: theme)
                                Text(theme.name).foregroundStyle(.primary)
                                Spacer()
                                if theme.id == model.themeID { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                    }
                    Stepper("Font size: \(Int(model.fontSize)) pt", value: $model.fontSize, in: 8...32, step: 1)
                }

                Section {
                    Toggle("Split at the fold", isOn: $model.splitAtFold)
                } header: {
                    Text("iPhone Duo")
                } footer: {
                    Text("When iPhone Duo is partly folded, show a terminal on each side of the fold instead of letting text run across it.")
                }

                Section {
                    NavigationLink("Known Hosts") { KnownHostsView() }
                } footer: {
                    Text("Trusted server keys sync between your devices through iCloud Keychain.")
                }

                Section {
                    NavigationLink { AboutView() } label: {
                        LabeledContent {
                            Text(Bundle.main.versionString).monospacedDigit()
                        } label: {
                            Label("About Tern", systemImage: "info.circle")
                        }
                    }
                } footer: {
                    Text("By Steve Karmeinsky, NetTek Ltd. Source code, support and nettek.uk links are in About.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $showAbout) { AboutView() }
            #if DEBUG
            .task { if ["about", "acknowledgements"].contains(DemoMode.screen) { showAbout = true } }
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

private struct ThemeSwatch: View {
    let theme: TerminalTheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach([1, 2, 3, 4, 5, 6], id: \.self) { i in
                Rectangle().fill(Color(rgb: theme.ansi[i])).frame(width: 6, height: 14)
            }
        }
        .padding(4)
        .background(Color(rgb: theme.background), in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct KnownHostsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            if model.knownHosts.value.entries.isEmpty {
                ContentUnavailableView("No known hosts", systemImage: "checkmark.shield")
            }
            ForEach(model.knownHosts.value.entries.keys.sorted(), id: \.self) { hostPort in
                VStack(alignment: .leading, spacing: 4) {
                    Text(hostPort).font(.body.monospaced())
                    ForEach(model.knownHosts.value.entries[hostPort] ?? [], id: \.self) { line in
                        Text("\(line.split(separator: " ").first ?? "")  \(SSHFingerprint.sha256(keyLine: line) ?? "")")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .swipeActions {
                    Button("Forget", role: .destructive) { model.knownHosts.value.entries[hostPort] = nil }
                }
            }
        }
        .navigationTitle("Known Hosts")
    }
}

extension Bundle {
    var versionString: String {
        let v = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
