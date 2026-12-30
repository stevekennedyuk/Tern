#if canImport(UIKit) && canImport(SwiftTerm)
import Foundation
import SwiftTerm
import TernKit
import UIKit

/// One open tab: a SwiftTerm view bound to one SSH shell.
///
/// The terminal view is owned by the session (not by SwiftUI), so scrollback, selection and
/// cursor state survive switching between sessions — switching is just re-parenting a view.
@MainActor
public final class TerminalSession: ObservableObject, Identifiable {
    public let id = UUID()
    public let host: HostProfile
    public let terminalView: TerminalView

    @Published public private(set) var title: String
    @Published public private(set) var state: SSHSessionState = .idle
    /// Output arrived while this session wasn't the one on screen.
    @Published public var hasUnseenOutput = false
    /// The host's port forwards and how each is doing, while connected.
    @Published public private(set) var forwards: [PortForwardStatus] = []

    /// Set by the session manager; unseen-output tracking only applies to background sessions.
    public var isForeground = false { didSet { if isForeground { hasUnseenOutput = false } } }
    /// Called when this session's terminal takes keyboard focus (e.g. tapped in a split pane).
    public var onFocus: (() -> Void)?

    private var shell: SSHShellSession?
    private let makeShell: @MainActor () throws -> SSHShellSession
    private var sentStartupCommand = false
    /// Latest grid size reported by the view; used for the PTY request on (re)connect.
    private var lastSize: (cols: Int, rows: Int)?
    private var pendingResize: DispatchWorkItem?

    /// Each step of the latest connection attempt, stamped with seconds since it began.
    /// Recorded for every host; shown in the terminal only when the host has verbose logging on.
    public var connectionLog: [String] { shell?.log ?? [] }

    public init(host: HostProfile, theme: TerminalTheme, fontSize: CGFloat,
                makeShell: @escaping @MainActor () throws -> SSHShellSession) {
        self.host = host
        self.title = host.displayName
        self.makeShell = makeShell
        let view = FocusReportingTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 480),
                                              font: Self.font(size: fontSize))
        self.terminalView = view
        terminalView.optionAsMetaKey = true
        terminalView.terminalDelegate = self
        apply(theme: theme)
        view.onFocus = { [weak self] in self?.onFocus?() }
    }

    // MARK: Lifecycle

    public func connect() {
        guard !state.isLive else { return }
        do {
            let shell = try makeShell()
            self.shell = shell
            sentStartupCommand = false
            shell.onOutput = { [weak self] bytes in
                MainActor.assumeIsolated { self?.receive(bytes) }
            }
            shell.onStateChange = { [weak self] newState in
                MainActor.assumeIsolated { self?.update(newState) }
            }
            shell.onForwardsChange = { [weak self] states in
                MainActor.assumeIsolated { self?.updateForwards(states) }
            }
            if host.isVerbose {
                shell.onLog = { [weak self] line in
                    MainActor.assumeIsolated { self?.terminalView.feed(text: "\u{1b}[2mdebug: \(line)\u{1b}[0m\r\n") }
                }
            }
            if let size = lastSize { shell.resize(cols: size.cols, rows: size.rows) }
            shell.start()
        } catch {
            update(.closed(reason: error.localizedDescription))
        }
    }

    public func disconnect() {
        shell?.close()
    }

    /// Opens an SFTP session on this session's connection.
    public func openSFTP() async throws -> SFTPClient {
        guard let shell, state == .connected else { throw SSHSessionError.notConnected }
        return try await shell.openSFTP()
    }

    public func reconnect() {
        shell?.onOutput = nil
        shell?.onStateChange = nil
        shell?.onLog = nil
        shell?.onForwardsChange = nil
        shell?.close()
        shell = nil
        state = .idle
        forwards = []
        terminalView.feed(text: "\r\n\u{1b}[2m── reconnecting to \(host.address) ──\u{1b}[0m\r\n")
        connect()
    }

    // MARK: Appearance

    public func apply(theme: TerminalTheme) {
        terminalView.installColors(theme.ansi.map(Self.termColor))
        terminalView.nativeForegroundColor = Self.uiColor(theme.foreground)
        terminalView.nativeBackgroundColor = Self.uiColor(theme.background)
        terminalView.caretColor = Self.uiColor(theme.cursor)
        terminalView.selectedTextBackgroundColor = Self.uiColor(theme.selection)
        terminalView.backgroundColor = Self.uiColor(theme.background)
    }

    public func apply(fontSize: CGFloat) {
        terminalView.font = Self.font(size: fontSize)
    }

    public static func font(size: CGFloat) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    // MARK: Internals

    /// Notes in the terminal when each forward starts listening or fails, once.
    private func updateForwards(_ states: [PortForwardStatus]) {
        for status in states {
            let before = forwards.first { $0.id == status.id }?.state
            guard status.state != before else { continue }
            switch status.state {
            case .listening:
                terminalView.feed(text: "\u{1b}[2m── forwarding \(status.forward.summary) ──\u{1b}[0m\r\n")
            case .failed(let why):
                terminalView.feed(text: "\u{1b}[2m── couldn't forward \(status.forward.summary): \(why) ──\u{1b}[0m\r\n")
            case .starting:
                break
            }
        }
        forwards = states
    }

    private func receive(_ bytes: [UInt8]) {
        terminalView.feed(byteArray: bytes[...])
        if !isForeground { hasUnseenOutput = true }
    }

    private func update(_ newState: SSHSessionState) {
        state = newState
        switch newState {
        case .connected:
            if !sentStartupCommand, let cmd = host.startupCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
                sentStartupCommand = true
                shell?.send(cmd + "\n")
            }
        case .closed(let reason):
            forwards = []
            let text = reason.map { "connection closed: \($0)" } ?? "connection closed"
            terminalView.feed(text: "\r\n\u{1b}[2m── \(text) ──\u{1b}[0m\r\n")
        default:
            break
        }
    }

    private static func termColor(_ rgb: UInt32) -> SwiftTerm.Color {
        SwiftTerm.Color(red8: UInt16(rgb >> 16 & 0xff), green8: UInt16(rgb >> 8 & 0xff), blue8: UInt16(rgb & 0xff))
    }

    static func uiColor(_ rgb: UInt32) -> UIColor {
        UIColor(red: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}

/// Reports when the terminal becomes first responder, so split panes know which one is focused.
final class FocusReportingTerminalView: TerminalView {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }
}

extension TerminalSession: TerminalViewDelegate {
    public func send(source: TerminalView, data: ArraySlice<UInt8>) {
        shell?.send(data)
    }

    public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        lastSize = (newCols, newRows)
        // Folding/unfolding animates through many sizes; only tell the server about the last one.
        pendingResize?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.shell?.resize(cols: newCols, rows: newRows) }
        pendingResize = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    public func setTerminalTitle(source: TerminalView, title: String) {
        self.title = title.isEmpty ? host.displayName : title
    }

    public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    public func scrolled(source: TerminalView, position: Double) {}

    public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        // Only open web links; never hand arbitrary schemes from remote output to the system.
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        UIApplication.shared.open(url)
    }

    public func clipboardCopy(source: TerminalView, content: Data) {
        // OSC 52 copy from the remote side.
        if let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }
}
#endif
