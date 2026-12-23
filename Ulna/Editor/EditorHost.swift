import AppKit
import SwiftUI
import UlnaHost
import UlnaLSP

/// Hosts the active document's AppKit editor. Each document keeps its own scroll view; switching tabs swaps it in.
struct EditorHost: NSViewRepresentable {
    let document: EditorDocument
    /// Space kept clear at the bottom so the floating glass status bar never hides the last line.
    var bottomInset: CGFloat = 0
    var diagnostics: [Diagnostic] = []
    var decorations: [ExtensionDecoration] = []
    /// Take the keyboard when shown. Only the active pane of a split does.
    var takesFocus = true

    func makeNSView(context: Context) -> EditorContainerView {
        EditorContainerView()
    }

    func updateNSView(_ view: EditorContainerView, context: Context) {
        view.show(document.editor, bottomInset: bottomInset, focus: takesFocus)
        document.editor.applyDiagnostics(diagnostics)
        document.editor.applyExtensionDecorations(decorations)
    }
}

final class EditorContainerView: NSView {
    private weak var current: NSScrollView?

    override var isFlipped: Bool { true }

    func show(_ controller: EditorController, bottomInset: CGFloat, focus: Bool = true) {
        let scrollView = controller.scrollView
        scrollView.automaticallyAdjustsContentInsets = false
        if scrollView.contentInsets.bottom != bottomInset {
            scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }
        guard current !== scrollView else { return }
        current?.removeFromSuperview()
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        addSubview(scrollView)
        current = scrollView
        // Focus after SwiftUI finishes this update pass.
        if focus { DispatchQueue.main.async { [weak controller] in controller?.focus() } }
    }
}
