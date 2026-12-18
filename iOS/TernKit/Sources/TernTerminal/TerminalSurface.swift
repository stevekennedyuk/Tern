#if canImport(UIKit) && canImport(SwiftTerm)
import SwiftTerm
import SwiftUI
import UIKit

/// Shows a session's terminal view inside SwiftUI.
///
/// The terminal view belongs to the session; this representable only borrows it, so it
/// wraps it in a container and only removes it on teardown if it is still ours. That makes
/// switching sessions cheap and safe even when SwiftUI builds the new surface first.
///
/// `isFocused` decides which pane gets the keyboard when the workspace is split. Focus is
/// only taken on a change (or when a session is first shown), so a keyboard the user has
/// dismissed stays dismissed.
public struct TerminalSurface: UIViewRepresentable {
    @ObservedObject var session: TerminalSession
    var isFocused: Bool

    public init(session: TerminalSession, isFocused: Bool = true) {
        self.session = session
        self.isFocused = isFocused
    }

    public final class Coordinator {
        var wasFocused = false
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> Container {
        let container = Container()
        container.wantsFocus = isFocused
        container.host(session.terminalView)
        context.coordinator.wasFocused = isFocused
        return container
    }

    public func updateUIView(_ container: Container, context: Context) {
        container.wantsFocus = isFocused
        container.host(session.terminalView)
        if isFocused, !context.coordinator.wasFocused {
            let view = session.terminalView
            DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        }
        context.coordinator.wasFocused = isFocused
    }

    public static func dismantleUIView(_ container: Container, coordinator: Coordinator) {
        container.release()
    }

    public final class Container: UIView {
        private weak var hosted: UIView?
        var wantsFocus = true

        func host(_ view: UIView) {
            guard view.superview !== self else { return }
            hosted?.removeFromSuperview()
            view.removeFromSuperview()
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
            hosted = view
            if window != nil, wantsFocus { DispatchQueue.main.async { _ = view.becomeFirstResponder() } }
        }

        func release() {
            if let hosted, hosted.superview === self { hosted.removeFromSuperview() }
            hosted = nil
        }

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, wantsFocus, let hosted { DispatchQueue.main.async { _ = hosted.becomeFirstResponder() } }
        }
    }
}
#endif
