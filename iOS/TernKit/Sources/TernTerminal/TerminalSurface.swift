#if canImport(UIKit) && canImport(SwiftTerm)
import SwiftTerm
import SwiftUI
import UIKit

/// Shows a session's terminal view inside SwiftUI.
///
/// The terminal view belongs to the session; this representable only borrows it, so it
/// wraps it in a container and only removes it on teardown if it is still ours. That makes
/// switching sessions cheap and safe even when SwiftUI builds the new surface first.
public struct TerminalSurface: UIViewRepresentable {
    @ObservedObject var session: TerminalSession

    public init(session: TerminalSession) {
        self.session = session
    }

    public func makeUIView(context: Context) -> Container {
        let container = Container()
        container.host(session.terminalView)
        return container
    }

    public func updateUIView(_ container: Container, context: Context) {
        container.host(session.terminalView)
    }

    public static func dismantleUIView(_ container: Container, coordinator: ()) {
        container.release()
    }

    public final class Container: UIView {
        private weak var hosted: UIView?

        func host(_ view: UIView) {
            guard view.superview !== self else { return }
            hosted?.removeFromSuperview()
            view.removeFromSuperview()
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
            hosted = view
            // Focus only when a session is newly shown, so a dismissed keyboard stays dismissed.
            if window != nil { DispatchQueue.main.async { _ = view.becomeFirstResponder() } }
        }

        func release() {
            if let hosted, hosted.superview === self { hosted.removeFromSuperview() }
            hosted = nil
        }

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, let hosted { DispatchQueue.main.async { _ = hosted.becomeFirstResponder() } }
        }
    }
}
#endif
