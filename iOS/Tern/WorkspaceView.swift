import SwiftUI
import TernKit
import TernTerminal

/// The terminal area: a tab strip of open sessions over one or two terminal panes.
struct WorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var columns: NavigationSplitViewVisibility

    var body: some View {
        VStack(spacing: 0) {
            if !model.sessions.isEmpty {
                SessionTabStrip()
                Divider()
            }
            Group {
                if model.sessions.isEmpty {
                    HostLauncher()
                } else {
                    PaneLayoutView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(rgb: model.activeSession.map { model.theme(for: $0.host).background } ?? model.theme.background))
        }
        .navigationTitle(model.activeSession?.title ?? "Tern")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Icon + title on every item so iPhone Duo can show them in its vertical side bar.
            ToolbarItem(placement: .primaryAction) {
                Button("New Session", systemImage: "plus") { model.showHostPicker = true }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button(model.manualSplit ? "Single Pane" : "Split",
                       systemImage: model.manualSplit ? "rectangle" : "rectangle.split.2x1") {
                    model.toggleManualSplit()
                }
                .disabled(model.sessions.isEmpty)
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("Reconnect", systemImage: "arrow.clockwise") { model.activeSession?.reconnect() }
                    .disabled(model.activeSession == nil)
            }
            // A primary item, so it shows in the iPhone toolbar rather than the ⋯ menu.
            ToolbarItem(placement: .primaryAction) {
                if let session = model.activeSession { SessionFilesButton(session: session) }
            }
        }
    }
}

// MARK: - Pane layout (fold-aware)

/// Lays out one or two terminal panes.
///
/// On iPhone Duo, when the device is partly folded the system reports the fold as a
/// *division* reserved region. Terminal text that crosses the fold is unreadable, so the
/// workspace splits into two panes, one each side of it: side by side when folded like a book,
/// top and bottom when folded like a laptop. Cameras that cover part of the display
/// (*occlusion* regions) are kept clear by insetting the affected pane, at the cost of a row
/// or column. Elsewhere — iPad, a flat open Duo — the user can split with ⌘D.
private struct PaneLayoutView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        GeometryReader { proxy in
            let layout = WorkspaceLayout.make(proxy: proxy, manualSplit: model.manualSplit, splitAtFold: model.splitAtFold)
            ZStack(alignment: .topLeading) {
                ForEach(layout.panes) { pane in
                    PaneView(pane: pane.id, showsFocus: layout.panes.count > 1)
                        .padding(pane.insets)
                        .frame(width: pane.frame.width, height: pane.frame.height)
                        .offset(x: pane.frame.minX, y: pane.frame.minY)
                }
            }
            .onChange(of: layout.panes.count > 1, initial: true) { _, split in
                model.setSplit(split)
            }
        }
    }
}

struct PaneGeometry: Identifiable, Equatable {
    let id: Int
    let frame: CGRect
    let insets: EdgeInsets
}

struct WorkspaceLayout {
    var panes: [PaneGeometry]

    /// Narrowest pane worth showing a terminal in.
    static let minimumPaneExtent: CGFloat = 160

    static func make(proxy: GeometryProxy, manualSplit: Bool, splitAtFold: Bool) -> WorkspaceLayout {
        let bounds = CGRect(origin: .zero, size: proxy.size)
        var division: CGRect?
        var occlusions: [CGRect] = []
        if #available(iOS 27.1, *) {
            if splitAtFold { division = proxy.reservedRegions(kind: .division).first?.frame }
            occlusions = proxy.reservedRegions(kind: .occlusion).map(\.frame)
        }
        let frames = paneFrames(in: bounds, division: division, manualSplit: manualSplit)
        return WorkspaceLayout(panes: frames.enumerated().map { index, frame in
            PaneGeometry(id: index, frame: frame, insets: insets(avoiding: occlusions, in: frame))
        })
    }

    static func paneFrames(in bounds: CGRect, division: CGRect?, manualSplit: Bool) -> [CGRect] {
        if let d = division?.intersection(bounds), !d.isNull {
            let first: CGRect
            let second: CGRect
            if d.height > d.width { // fold runs vertically: book pose → side by side
                first = CGRect(x: 0, y: 0, width: d.minX, height: bounds.height)
                second = CGRect(x: d.maxX, y: 0, width: bounds.width - d.maxX, height: bounds.height)
                if first.width >= minimumPaneExtent, second.width >= minimumPaneExtent { return [first, second] }
            } else {                // fold runs horizontally: laptop pose → stacked
                first = CGRect(x: 0, y: 0, width: bounds.width, height: d.minY)
                second = CGRect(x: 0, y: d.maxY, width: bounds.width, height: bounds.height - d.maxY)
                if first.height >= minimumPaneExtent, second.height >= minimumPaneExtent { return [first, second] }
            }
            // One side too small to use: keep the whole terminal on the larger side, clear of the fold.
            return [first.width * first.height >= second.width * second.height ? first : second]
        }
        if manualSplit {
            let gap: CGFloat = 1
            if bounds.width >= bounds.height, bounds.width / 2 >= minimumPaneExtent {
                let w = (bounds.width - gap) / 2
                return [CGRect(x: 0, y: 0, width: w, height: bounds.height),
                        CGRect(x: w + gap, y: 0, width: w, height: bounds.height)]
            }
            if bounds.height / 2 >= minimumPaneExtent {
                let h = (bounds.height - gap) / 2
                return [CGRect(x: 0, y: 0, width: bounds.width, height: h),
                        CGRect(x: 0, y: h + gap, width: bounds.width, height: h)]
            }
        }
        return [bounds]
    }

    /// Insets a pane away from any occlusion (camera, Dynamic Island) overlapping it,
    /// pushing in from whichever edge needs the least space.
    static func insets(avoiding occlusions: [CGRect], in pane: CGRect) -> EdgeInsets {
        var result = EdgeInsets()
        for o in occlusions where o.intersects(pane) {
            let top = o.maxY - pane.minY
            let bottom = pane.maxY - o.minY
            let leading = o.maxX - pane.minX
            let trailing = pane.maxX - o.minX
            switch min(top, bottom, leading, trailing) {
            case top: result.top = max(result.top, top)
            case bottom: result.bottom = max(result.bottom, bottom)
            case leading: result.leading = max(result.leading, leading)
            default: result.trailing = max(result.trailing, trailing)
            }
        }
        return result
    }
}

/// One pane: a terminal, or a host launcher if the pane is empty.
private struct PaneView: View {
    @EnvironmentObject private var model: AppModel
    let pane: Int
    let showsFocus: Bool

    var body: some View {
        let isFocused = !showsFocus || model.focusedPane == pane
        ZStack(alignment: .top) {
            if let session = model.session(model.sessionID(inPane: pane)) {
                TerminalSurface(session: session, isFocused: isFocused)
                    .id(session.id)
                SessionStatusBanner(session: session)
            } else {
                PaneLauncher(pane: pane)
            }
        }
        .overlay {
            if showsFocus {
                Rectangle()
                    .strokeBorder(isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .clipped()
    }
}

/// Shown in an empty pane: pick a running session or open a host here.
private struct PaneLauncher: View {
    @EnvironmentObject private var model: AppModel
    let pane: Int

    var body: some View {
        let onScreen = Set(model.paneSessionIDs.compactMap { $0 })
        let others = model.sessions.filter { !onScreen.contains($0.id) }
        List {
            if !others.isEmpty {
                Section("Show session") {
                    ForEach(others) { session in
                        Button {
                            model.focusPane(pane)
                            model.activeSessionID = session.id
                        } label: { SessionRow(session: session) }
                    }
                }
            }
            Section("Open host") {
                ForEach(model.sortedHosts) { host in
                    Button { model.open(host, inPane: pane) } label: { HostRow(host: host) }
                        .buttonStyle(.plain)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .simultaneousGesture(TapGesture().onEnded { model.focusPane(pane) })
    }
}

/// Shown when no session is open: the saved hosts, so a new device is ready to connect
/// as soon as they arrive from iCloud Keychain, without opening the sidebar first.
private struct HostLauncher: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.hosts.value.isEmpty {
            ContentUnavailableView {
                Label("No hosts yet", systemImage: "server.rack")
            } description: {
                Text("Hosts you add on any of your devices appear here through iCloud Keychain.")
            } actions: {
                Button("Add Host") { model.editingHost = HostProfile() }.buttonStyle(.borderedProminent)
            }
        } else {
            List {
                Section {
                    ForEach(recent) { host in
                        HostListRow(host: host)
                            .contextMenu {
                                Button { model.open(host) } label: { Label("Open Terminal", systemImage: "terminal") }
                                Button { model.browseFiles(on: host) } label: { Label("Browse Files", systemImage: "folder") }
                                Button { model.editingHost = host } label: { Label("Edit", systemImage: "pencil") }
                            }
                    }
                } header: {
                    Text("Connect to a host")
                }
                Section {
                    Button { model.editingHost = HostProfile() } label: { Label("Add Host", systemImage: "plus") }
                }
            }
            .refreshable { model.refreshFromCloud() }
        }
    }

    /// Most recently used first, then by name.
    private var recent: [HostProfile] {
        model.hosts.value.sorted {
            switch ($0.lastConnected, $1.lastConnected) {
            case let (a?, b?): return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
        }
    }
}

// MARK: - Tabs and status

private struct SessionTabStrip: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(model.sessions.enumerated()), id: \.element.id) { index, session in
                        SessionTab(session: session, index: index, isActive: session.id == model.activeSessionID)
                            .id(session.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: model.activeSessionID) { _, id in
                withAnimation { proxy.scrollTo(id) }
            }
        }
        .background(.bar)
    }
}

private struct SessionTab: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: TerminalSession
    let index: Int
    let isActive: Bool

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(state: session.state)
            Text(session.title)
                .font(.callout)
                .lineLimit(1)
                .frame(maxWidth: 180)
            if session.hasUnseenOutput && !isActive {
                Circle().fill(.tint).frame(width: 6, height: 6)
            }
            Button { model.close(session) } label: {
                Image(systemName: "xmark").font(.caption2.weight(.bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Close \(session.title)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isActive ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { model.activeSessionID = session.id }
        .contextMenu { SessionMenu(session: session) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(index < 9 ? "Command-\(index + 1)" : "")
    }
}

/// Overlay shown while connecting or after the connection drops.
private struct SessionStatusBanner: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: TerminalSession
    @State private var copied = false

    private func copyLog() {
        let header = "Tern \(Bundle.main.versionString) connection log for \(session.host.address)"
        UIPasteboard.general.string = ([header] + session.connectionLog).joined(separator: "\n")
        copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    var body: some View {
        switch session.state {
        case .idle, .connecting:
            HStack(spacing: 8) {
                ProgressView()
                Text("Connecting to \(session.host.address)…").font(.callout)
            }
            .padding(10)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 12)
        case .closed(let reason):
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "bolt.horizontal.circle").foregroundStyle(.secondary)
                    Text(reason ?? "Disconnected")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    Button("Reconnect") { session.reconnect() }.buttonStyle(.borderedProminent)
                    Button("Close") { model.close(session) }.buttonStyle(.bordered)
                    Spacer(minLength: 0)
                    if !session.connectionLog.isEmpty {
                        Button(copied ? "Copied" : "Copy Log") { copyLog() }
                            .buttonStyle(.bordered)
                            .fixedSize()
                        .accessibilityLabel(copied ? "Log copied" : "Copy connection log")
                    }
                }
                .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: 520, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.top, 12)
            .padding(.horizontal)
        case .connected:
            EmptyView()
        }
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double(rgb >> 16 & 0xff) / 255, green: Double(rgb >> 8 & 0xff) / 255, blue: Double(rgb & 0xff) / 255)
    }
}

/// Opens the file browser for a session; only enabled while it's connected.
private struct SessionFilesButton: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: TerminalSession

    var body: some View {
        Button("Files", systemImage: "folder") { model.browseFiles(in: session) }
            .disabled(session.state != .connected)
    }
}
