import SwiftUI
import TernKit
import TernTerminal

/// The terminal area: a tab strip of open sessions over the active terminal.
struct WorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var columns: NavigationSplitViewVisibility

    var body: some View {
        VStack(spacing: 0) {
            if !model.sessions.isEmpty {
                SessionTabStrip()
                Divider()
            }
            ZStack(alignment: .top) {
                if let session = model.activeSession {
                    TerminalSurface(session: session)
                        .id(session.id)
                    SessionStatusBanner(session: session)
                } else {
                    ContentUnavailableView {
                        Label("No session", systemImage: "terminal")
                    } description: {
                        Text("Pick a host to connect.")
                    } actions: {
                        Button("New Session") { model.showHostPicker = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(rgb: model.activeSession.map { model.theme(for: $0.host).background } ?? model.theme.background))
        }
        .navigationTitle(model.activeSession?.title ?? "Tern")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.showHostPicker = true } label: { Label("New Session", systemImage: "plus") }
            }
        }
    }
}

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
            HStack(spacing: 12) {
                Image(systemName: "bolt.horizontal.circle").foregroundStyle(.secondary)
                Text(reason ?? "Disconnected").font(.callout).lineLimit(2)
                Button("Reconnect") { session.reconnect() }.buttonStyle(.borderedProminent)
                Button("Close") { model.close(session) }.buttonStyle(.bordered)
            }
            .padding(10)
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
