import AppKit
import SwiftUI

/// The suggestion popup: a Liquid Glass view placed inside the editor (not a separate window), so the glass
/// refracts the code underneath. The text view stays first responder; the popup never takes focus.
final class CompletionPopup: NSView {
    private let glass = NSGlassEffectView()
    private let hostingView: NSHostingView<CompletionListView>
    private let model: CompletionModel

    init(model: CompletionModel) {
        self.model = model
        hostingView = NSHostingView(rootView: CompletionListView(model: model))
        super.init(frame: .zero)
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        glass.cornerRadius = 12
        glass.style = .regular
        // A light tint keeps rows legible over busy code while staying glass.
        glass.tintColor = NSColor.textBackgroundColor.withAlphaComponent(0.55)
        glass.contentView = hostingView
        addSubview(glass)
        shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
            shadow.shadowBlurRadius = 14
            shadow.shadowOffset = NSSize(width: 0, height: -4)
            return shadow
        }()
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityIdentifier("completion.popup")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    var isShowing: Bool { !isHidden && superview != nil }

    /// Shows the popup in `container` under `caretRect` (container coordinates), flipping above near the bottom.
    func show(in container: NSView, below caretRect: NSRect, bottomReserve: CGFloat) {
        if superview !== container {
            removeFromSuperview()
            container.addSubview(self, positioned: .above, relativeTo: nil)
        }
        let measured = CompletionListView.size(for: model)
        let size = NSSize(width: min(measured.width, container.bounds.width - 12),
                          height: min(measured.height, container.bounds.height - 12))
        guard size.width > 1, size.height > 1 else { return }
        let area = container.bounds
        var origin = NSPoint(x: caretRect.minX - 26, y: caretRect.maxY + 3)
        if origin.y + size.height > area.maxY - bottomReserve, caretRect.minY - size.height - 3 > area.minY {
            origin.y = caretRect.minY - size.height - 3
        }
        origin.x = max(area.minX + 6, min(origin.x, area.maxX - size.width - 6))
        frame = NSRect(origin: origin, size: size)
        glass.frame = NSRect(origin: .zero, size: size)
        hostingView.frame = glass.bounds
        isHidden = false
    }

    func dismiss() {
        isHidden = true
    }
}
