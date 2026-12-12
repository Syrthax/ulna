import AppKit
import UlnaCore
import UlnaLSP

/// Draws wavy squiggles under diagnostic ranges, on top of the text view. Purely visual: it reads layout
/// geometry and never mutates text, attributes, or layout. Clicks pass through to the text view.
final class DiagnosticOverlayView: NSView {
    weak var controller: EditorController?
    var diagnostics: [Diagnostic] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !diagnostics.isEmpty, let controller,
              let layoutManager = controller.textView.textLayoutManager else { return }
        let index = controller.lineIndex
        let origin = controller.textView.textContainerOrigin
        let visible = dirtyRect.intersection(bounds)

        for diagnostic in diagnostics.prefix(2000) where diagnostic.severity != .hint {
            var range = index.nsRange(of: diagnostic.range)
            if range.length == 0 {
                let next = index.clamp(NSRange(location: range.location, length: 1))
                range = next.length > 0 ? next : index.clamp(NSRange(location: range.location - 1, length: 1))
            }
            guard range.length > 0, let textRange = controller.textRange(for: range) else { continue }
            color(for: diagnostic.severity).setStroke()
            layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, baseline, _ in
                let rect = frame.offsetBy(dx: origin.x, dy: origin.y)
                guard rect.width > 0, rect.intersects(visible.insetBy(dx: 0, dy: -4)) else { return true }
                Self.squiggle(from: rect.minX, to: rect.maxX, y: rect.minY + max(baseline, rect.height - 3) + 2)
                return true
            }
        }
    }

    private static func squiggle(from start: CGFloat, to end: CGFloat, y: CGFloat) {
        let path = NSBezierPath()
        let step: CGFloat = 2
        let amplitude: CGFloat = 1.2
        var x = start
        var goingUp = true
        path.move(to: NSPoint(x: x, y: y))
        while x < end {
            x = min(x + step, end)
            path.line(to: NSPoint(x: x, y: y + (goingUp ? -amplitude : amplitude)))
            goingUp.toggle()
        }
        path.lineWidth = 1
        path.lineJoinStyle = .round
        path.stroke()
    }

    private func color(for severity: DiagnosticSeverity) -> NSColor {
        switch severity {
        case .error: .systemRed
        case .warning: .systemOrange
        case .information, .hint: .systemBlue
        }
    }
}
