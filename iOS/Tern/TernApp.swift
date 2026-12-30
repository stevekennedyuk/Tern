import SwiftUI

@main
struct TernApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
        }
        .commands { SessionCommands(model: model) }
    }
}

/// Hardware-keyboard shortcuts (shown when holding ⌘ on iPad).
struct SessionCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandMenu("Session") {
            Button("New Session…") { model.showHostPicker = true }
                .keyboardShortcut("t")
            Button("Close Session") { model.closeActiveSession() }
                .keyboardShortcut("w")
                .disabled(model.activeSession == nil)
            Button("Reconnect") { model.activeSession?.reconnect() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.activeSession == nil)
            Button("Duplicate Session") { if let s = model.activeSession { model.duplicate(s) } }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(model.activeSession == nil)
            Button("Browse Files…") { if let s = model.activeSession { model.browseFiles(in: s) } }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(model.activeSession == nil)
            Divider()
            Button(model.manualSplit ? "Single Pane" : "Split Pane") { model.toggleManualSplit() }
                .keyboardShortcut("d")
                .disabled(model.sessions.isEmpty)
            Button("Other Pane") { model.focusPane(1 - model.focusedPane) }
                .keyboardShortcut("]")
                .disabled(!model.isSplit)
            Divider()
            Button("Next Session") { model.selectAdjacent(+1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Session") { model.selectAdjacent(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            ForEach(1..<10) { n in
                Button("Session \(n)") { model.selectSession(at: n - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(n)")))
                    .disabled(model.sessions.count < n)
            }
        }
        CommandMenu("View") {
            Button("Bigger Text") { model.fontSize += 1 }.keyboardShortcut("+")
            Button("Smaller Text") { model.fontSize -= 1 }.keyboardShortcut("-")
            Button("Actual Size") { model.fontSize = AppModel.defaultFontSize }.keyboardShortcut("0")
        }
    }
}
