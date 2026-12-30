import SwiftUI
import TernKit
import TernTerminal

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showKeys: Bool
    @Binding var showSettings: Bool

    var body: some View {
        List(selection: $model.activeSessionID) {
            if !model.sessions.isEmpty {
                Section("Sessions") {
                    ForEach(model.sessions) { session in
                        SessionRow(session: session)
                            .tag(Optional(session.id))
                            .swipeActions { Button("Close", role: .destructive) { model.close(session) } }
                            .contextMenu { SessionMenu(session: session) }
                    }
                }
            }
            Section("Hosts") {
                if model.hosts.value.isEmpty {
                    Button { model.editingHost = HostProfile() } label: {
                        Label("Add your first host", systemImage: "plus.circle")
                    }
                }
                ForEach(model.sortedHosts) { host in
                    HostListRow(host: host)
                        .swipeActions {
                            Button("Delete", role: .destructive) { model.delete(host) }
                            Button("Edit") { model.editingHost = host }.tint(.blue)
                        }
                        .swipeActions(edge: .leading) {
                            Button("Files") { model.browseFiles(on: host) }.tint(.indigo)
                        }
                        .contextMenu {
                            Button { model.open(host) } label: { Label("Open Terminal", systemImage: "terminal") }
                            Button { model.browseFiles(on: host) } label: { Label("Browse Files", systemImage: "folder") }
                            Button { model.editingHost = host } label: { Label("Edit", systemImage: "pencil") }
                            Button(role: .destructive) { model.delete(host) } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            }
        }
        .refreshable { model.refreshFromCloud() }
        .navigationTitle("Tern")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.editingHost = HostProfile() } label: { Label("Add Host", systemImage: "plus") }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button { showKeys = true } label: { Label("Keys", systemImage: "key") }
                Spacer()
                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
            }
        }
    }
}

/// A saved host in a list: tap the row for a terminal, or the folder button for its files.
struct HostListRow: View {
    @EnvironmentObject private var model: AppModel
    let host: HostProfile

    var body: some View {
        HStack(spacing: 12) {
            Button { model.open(host) } label: { HostRow(host: host) }
                .buttonStyle(.plain)
            Button { model.browseFiles(on: host) } label: {
                Image(systemName: "folder")
                    .font(.body)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Browse files on \(host.displayName)")
            .help("Browse files")
        }
    }
}

struct HostRow: View {
    let host: HostProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(host.displayName).font(.body)
            Text(host.address).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct SessionRow: View {
    @ObservedObject var session: TerminalSession

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(state: session.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).lineLimit(1)
                Text(session.host.address).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if session.hasUnseenOutput {
                Circle().fill(.tint).frame(width: 7, height: 7).accessibilityLabel("New output")
            }
        }
    }
}

struct StatusDot: View {
    let state: SSHSessionState

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch state {
        case .connected: return .green
        case .connecting, .idle: return .orange
        case .closed: return .gray
        }
    }

    private var label: String {
        switch state {
        case .connected: return "Connected"
        case .connecting, .idle: return "Connecting"
        case .closed: return "Disconnected"
        }
    }
}

struct SessionMenu: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: TerminalSession

    var body: some View {
        Button { session.reconnect() } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
        Button { model.duplicate(session) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { model.browseFiles(in: session) } label: { Label("Browse Files", systemImage: "folder") }
            .disabled(session.state != .connected)
        if !session.forwards.isEmpty {
            Section("Port Forwarding") {
                ForEach(session.forwards) { status in
                    Label(Self.describe(status), systemImage: Self.icon(status.state))
                }
            }
        }
        Button(role: .destructive) { model.close(session) } label: { Label("Close", systemImage: "xmark") }
    }

    static func describe(_ status: PortForwardStatus) -> String {
        switch status.state {
        case .starting: return "\(status.forward.summary): starting"
        case .listening: return status.forward.summary
        case .failed(let why): return "\(status.forward.summary): \(why)"
        }
    }

    static func icon(_ state: PortForwardStatus.State) -> String {
        switch state {
        case .starting: return "hourglass"
        case .listening: return "arrow.left.arrow.right"
        case .failed: return "exclamationmark.triangle"
        }
    }
}

/// Quick picker for ⌘T / the "+" in the tab strip.
struct HostPickerView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List(filtered) { host in
                Button {
                    dismiss()
                    model.open(host)
                } label: { HostRow(host: host) }
                .buttonStyle(.plain)
            }
            .overlay {
                if model.hosts.value.isEmpty {
                    ContentUnavailableView("No hosts yet", systemImage: "server.rack", description: Text("Add a host from the sidebar."))
                }
            }
            .searchable(text: $query)
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private var filtered: [HostProfile] {
        let hosts = model.hosts.value.sorted { ($0.lastConnected ?? .distantPast) > ($1.lastConnected ?? .distantPast) }
        guard !query.isEmpty else { return hosts }
        return hosts.filter { $0.displayName.localizedCaseInsensitiveContains(query) || $0.address.localizedCaseInsensitiveContains(query) }
    }
}
