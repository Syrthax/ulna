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
    private weak var currentMinimap: MinimapView?
    private var bottomInset: CGFloat = 0

    override var isFlipped: Bool { true }

    func show(_ controller: EditorController, bottomInset: CGFloat, focus: Bool = true) {
        let scrollView = controller.scrollView
        scrollView.automaticallyAdjustsContentInsets = false
        if scrollView.contentInsets.bottom != bottomInset {
            scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }
        self.bottomInset = bottomInset
        let showsMinimap = controller.minimapVisible
        if current === scrollView, (currentMinimap != nil) == showsMinimap {
            layoutChildren()
            return
        }
        current?.removeFromSuperview()
        currentMinimap?.removeFromSuperview()
        scrollView.autoresizingMask = []
        addSubview(scrollView)
        current = scrollView
        if showsMinimap {
            addSubview(controller.minimap)
            currentMinimap = controller.minimap
        } else {
            currentMinimap = nil
        }
        layoutChildren()
        // Focus after SwiftUI finishes this update pass.
        if focus { DispatchQueue.main.async { [weak controller] in controller?.focus() } }
    }

    /// The minimap setting changed while this editor is shown.
    func refreshMinimap(for controller: EditorController) {
        show(controller, bottomInset: bottomInset, focus: false)
    }

    override func layout() {
        super.layout()
        layoutChildren()
    }

    /// The minimap sits at the right edge, above the floating status bar; the editor takes the rest.
    private func layoutChildren() {
        let minimapWidth = currentMinimap == nil || bounds.width < 500 ? 0 : MinimapView.width
        current?.frame = NSRect(x: 0, y: 0, width: bounds.width - minimapWidth, height: bounds.height)
        if let currentMinimap {
            currentMinimap.isHidden = minimapWidth == 0
            currentMinimap.frame = NSRect(x: bounds.width - minimapWidth, y: 0, width: minimapWidth, height: max(bounds.height - bottomInset, 0))
            currentMinimap.needsDisplay = true
        }
    }
}
