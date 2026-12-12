import AppKit
import UlnaCore
import UlnaLSP

/// Draws wavy squiggles under diagnostic ranges, on top of the text view. Purely visual: it reads layout
/// geometry and never mutates text, attributes, or layout. Clicks pass through to the text view.
final class DiagnosticOverlayView: NSView {
    weak var controller: EditorController?
    var diagnostics: [Diagnostic] = [] { didSet { needsDisplay = true } }
    /// The bracket pair at the caret, and every selection when there is more than one (extra cursors).
    private var bracketRanges: [NSRange] = []
    private var multiSelections: [NSRange] = []
    /// Where each fold's "⋯" marker was last drawn, for clicks.
    private var foldMarkers: [(rect: NSRect, index: Int)] = []

    func update(brackets: [NSRange], selections: [NSRange]) {
        guard brackets != bracketRanges || selections != multiSelections else { return }
        bracketRanges = brackets
        multiSelections = selections
        needsDisplay = true
    }

    func foldMarker(at point: NSPoint) -> Int? {
        foldMarkers.first { $0.rect.insetBy(dx: -2, dy: -2).contains(point) }?.index
    }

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
        guard let controller, let layoutManager = controller.textView.textLayoutManager else { return }
        let index = controller.lineIndex
        let origin = controller.textView.textContainerOrigin
        let visible = dirtyRect.intersection(bounds)
        drawSelections(controller, layoutManager, origin: origin, visible: visible)
        drawBrackets(controller, layoutManager, origin: origin, visible: visible)
        drawFoldMarkers(controller, layoutManager, origin: origin, visible: visible)

        for diagnostic in diagnostics.prefix(2000) where diagnostic.severity != .hint && !diagnostics.isEmpty {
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

    // MARK: - Brackets, extra cursors, folds

    private func rects(for range: NSRange, _ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint) -> [NSRect] {
        guard let textRange = controller.textRange(for: range) else { return [] }
        var found: [NSRect] = []
        layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            found.append(frame.offsetBy(dx: origin.x, dy: origin.y))
            return true
        }
        return found
    }

    private func drawBrackets(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        for range in bracketRanges {
            for rect in rects(for: range, controller, layout, origin: origin) where rect.intersects(visible) {
                let box = NSBezierPath(roundedRect: rect.insetBy(dx: -0.5, dy: 1), xRadius: 2, yRadius: 2)
                NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
                box.fill()
                NSColor.controlAccentColor.withAlphaComponent(0.7).setStroke()
                box.lineWidth = 1
                box.stroke()
            }
        }
    }

    /// With several cursors the system draws one caret; draw them all (and tint extra selections).
    private func drawSelections(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        guard multiSelections.count > 1 else { return }
        let caretColor = controller.textView.insertionPointColor ?? .labelColor
        for range in multiSelections {
            if range.length == 0 {
                let probe = NSRange(location: max(range.location - 1, 0), length: range.location > 0 ? 1 : 0)
                let before = range.location > 0
                guard let rect = rects(for: probe, controller, layout, origin: origin).last, rect.intersects(visible) else { continue }
                caretColor.setFill()
                NSRect(x: before ? rect.maxX : rect.minX, y: rect.minY, width: 1.5, height: rect.height).fill()
            } else {
                controller.theme.selection.withAlphaComponent(0.55).setFill()
                for rect in rects(for: range, controller, layout, origin: origin) where rect.intersects(visible) { rect.fill() }
            }
        }
    }

    /// A "⋯" pill at the end of each folded block's first line.
    private func drawFoldMarkers(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        foldMarkers = []
        for (foldIndex, fold) in controller.foldedRanges.enumerated() where fold.location >= 2 {
            // The last character of the line above the hidden text (before its newline).
            let probe = NSRange(location: fold.location - 2, length: 1)
            guard let rect = rects(for: probe, controller, layout, origin: origin).last else { continue }
            let pill = NSRect(x: rect.maxX + 6, y: rect.minY + 2, width: 22, height: max(rect.height - 4, 8))
            guard pill.intersects(visible) else { continue }
            let path = NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
            NSColor.secondaryLabelColor.withAlphaComponent(0.22).setFill()
            path.fill()
            let dots = "⋯" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let size = dots.size(withAttributes: attributes)
            dots.draw(at: NSPoint(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2), withAttributes: attributes)
            foldMarkers.append((pill, foldIndex))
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
