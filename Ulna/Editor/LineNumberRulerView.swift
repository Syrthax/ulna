import AppKit
import UlnaCore

/// Gutter with line numbers for a TextKit 2 text view. Reads layout only; never mutates text or layout.
final class LineNumberRulerView: NSRulerView {
    weak var controller: EditorController?
    var theme: EditorTheme { didSet { needsDisplay = true } }

    init(scrollView: NSScrollView, textView: NSTextView, theme: EditorTheme) {
        self.theme = theme
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 44
        // Since macOS 14 views don't clip by default and dirty rects may exceed bounds;
        // without this the gutter background paints over the text view.
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        // Never loaded from a nib. Return a harmless instance rather than trapping.
        self.theme = .standard
        super.init(coder: coder)
    }

    override var isFlipped: Bool { true }

    /// The pointer is over the gutter: show fold chevrons for every foldable line, not just folded ones.
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    /// The line under the pointer, for VS Code's faint "click to add a breakpoint" dot.
    private var hoveredLine: Int? { didSet { if hoveredLine != oldValue { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        hoveredLine = nil
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // Over a fold chevron the click folds, so no breakpoint dot there.
        guard controller?.onGutterClick != nil, let line = line(at: point),
              point.x < ruleThickness - 24 || controller?.foldState(ofLine: line) == EditorController.FoldState.none else {
            hoveredLine = nil
            return
        }
        hoveredLine = line
    }

    /// The logical line at a point in the gutter; nil below the last line.
    private func line(at point: NSPoint) -> Int? {
        guard let controller, let textView = clientView as? NSTextView else { return nil }
        let inText = textView.convert(point, from: self)
        guard inText.y <= textView.bounds.height else { return nil }
        let length = (textView.string as NSString).length
        let offset = min(textView.characterIndexForInsertion(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: inText.y)), length)
        return controller.lineIndex.line(containing: offset)
    }

    /// A click on a chevron folds or unfolds that line; a click on the number toggles a breakpoint.
    override func mouseDown(with event: NSEvent) {
        guard let controller, let textView = clientView as? NSTextView else { return super.mouseDown(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        let inText = textView.convert(point, from: self)
        let length = (textView.string as NSString).length
        // Below the last line there is nothing to toggle.
        guard inText.y <= textView.bounds.height else { return super.mouseDown(with: event) }
        let offset = min(textView.characterIndexForInsertion(at: NSPoint(x: textView.textContainerOrigin.x + 1, y: inText.y)), length)
        let line = controller.lineIndex.line(containing: offset)
        if point.x >= ruleThickness - 24 {
            if controller.foldState(ofLine: line) != .none { controller.toggleFold(atLine: line); return }
        }
        guard let onGutterClick = controller.onGutterClick else { return super.mouseDown(with: event) }
        onGutterClick(line)
    }
    override var requiredThickness: CGFloat { ruleThickness }

    /// Widens the gutter as the number of digits grows.
    func updateThickness(lineCount: Int) {
        let digits = max(String(lineCount).count, 2)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let wanted = ceil(CGFloat(digits) * digitWidth + 38)
        if abs(wanted - ruleThickness) > 0.5 { ruleThickness = wanted }
    }

    private var numberFont: NSFont {
        .monospacedDigitSystemFont(ofSize: max(theme.font.pointSize - 1, 9), weight: .regular)
    }

    private func drawChevron(folded: Bool, centerY: CGFloat) {
        let center = NSPoint(x: ruleThickness - 12, y: centerY)
        let path = NSBezierPath()
        if folded {
            path.move(to: NSPoint(x: center.x - 2, y: center.y - 3.5))
            path.line(to: NSPoint(x: center.x + 2, y: center.y))
            path.line(to: NSPoint(x: center.x - 2, y: center.y + 3.5))
        } else {
            path.move(to: NSPoint(x: center.x - 3.5, y: center.y - 2))
            path.line(to: NSPoint(x: center.x, y: center.y + 2))
            path.line(to: NSPoint(x: center.x + 3.5, y: center.y - 2))
        }
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        (folded ? theme.activeLineNumber : theme.lineNumber).setStroke()
        path.stroke()
    }

    /// A bar beside the line numbers: green for added, blue for modified, a red notch where lines were removed.
    private func drawChangeMarker(_ marker: EditorController.ChangeMarker, y: CGFloat, height: CGFloat, firstFragment: Bool) {
        switch marker {
        case .added:
            NSColor.systemGreen.setFill()
            NSRect(x: 2, y: y, width: 3, height: height).fill()
        case .modified:
            NSColor.systemBlue.setFill()
            NSRect(x: 2, y: y, width: 3, height: height).fill()
        case .deletedAbove:
            guard firstFragment else { return }
            let notch = NSBezierPath()
            notch.move(to: NSPoint(x: 1, y: y - 3))
            notch.line(to: NSPoint(x: 8, y: y))
            notch.line(to: NSPoint(x: 1, y: y + 3))
            notch.close()
            NSColor.systemRed.setFill()
            notch.fill()
        }
    }

    /// A red dot left of the number, like VS Code: solid when bound, hollow grey when the debugger couldn't place
    /// it, faint under the pointer to show a click would add one.
    private enum Dot { case bound, unbound, hint }

    private func drawBreakpoint(y: CGFloat, height: CGFloat, _ kind: Dot) {
        let diameter = min(max(height * 0.55, 7), 10)
        let rect = NSRect(x: 9 - diameter / 2, y: y + (height - diameter) / 2, width: diameter, height: diameter)
        let path = NSBezierPath(ovalIn: rect)
        switch kind {
        case .bound:
            NSColor.systemRed.setFill()
            path.fill()
        case .unbound:
            NSColor.secondaryLabelColor.setStroke()
            path.lineWidth = 1.2
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.6, dy: 0.6)).stroke()
        case .hint:
            NSColor.systemRed.withAlphaComponent(0.38).setFill()
            path.fill()
        }
    }

    /// The paused line: a green arrow over the number, like Xcode.
    private func drawExecutionArrow(y: CGFloat, height: CGFloat) {
        let rect = NSRect(x: 5, y: y + 1, width: ruleThickness - 9, height: max(height - 2, 10))
        let path = NSBezierPath()
        let tip: CGFloat = 6
        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - tip, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX, y: rect.midY))
        path.line(to: NSPoint(x: rect.maxX - tip, y: rect.maxY))
        path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.close()
        NSColor.systemGreen.withAlphaComponent(0.55).setFill()
        path.fill()
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.background.setFill()
        bounds.intersection(dirtyRect).fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let controller,
              let textView = clientView as? NSTextView,
              let layoutManager = textView.textLayoutManager,
              let contentManager = layoutManager.textContentManager else { return }

        let index = controller.lineIndex
        let visible = textView.visibleRect
        let origin = textView.textContainerOrigin
        let caretLine = index.line(containing: textView.selectedRange().location)
        let documentStart = contentManager.documentRange.location
        let start = layoutManager.textLayoutFragment(for: CGPoint(x: 0, y: visible.minY))?.rangeInElement.location
            ?? documentStart

        let normal: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: theme.lineNumber]
        let active: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: theme.activeLineNumber]

        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > visible.maxY { return false }
            let fragmentOffset = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)

            for lineFragment in fragment.textLineFragments {
                let offset = fragmentOffset + lineFragment.characterRange.location
                let line = index.line(containing: offset)
                let bounds = lineFragment.typographicBounds
                let yInText = frame.minY + bounds.minY + origin.y
                let y = convert(NSPoint(x: 0, y: yInText), from: textView).y
                let isFirstFragment = index.lineStarts.indices.contains(line) && index.lineStarts[line] == offset
                if let marker = controller.changeMarker(ofLine: line) {
                    drawChangeMarker(marker, y: y, height: bounds.height, firstFragment: isFirstFragment)
                }
                // Only label the first visual line of each logical line (skip soft-wrapped continuations).
                guard isFirstFragment else { continue }

                let hasBreakpoint = controller.breakpointLines.contains(line)
                if hasBreakpoint {
                    drawBreakpoint(y: y, height: bounds.height, controller.unverifiedBreakpoints.contains(line) ? .unbound : .bound)
                } else if line == hoveredLine {
                    drawBreakpoint(y: y, height: bounds.height, .hint)
                }
                if controller.executionLine == line { drawExecutionArrow(y: y, height: bounds.height) }
                let label = "\(line + 1)" as NSString
                var attributes = line == caretLine ? active : normal
                if controller.executionLine == line { attributes[.foregroundColor] = NSColor.white }
                let size = label.size(withAttributes: attributes)
                let baselineOffset = (bounds.height - size.height) / 2
                label.draw(
                    at: NSPoint(x: ruleThickness - size.width - 20, y: y + baselineOffset),
                    withAttributes: attributes
                )
                switch controller.foldState(ofLine: line) {
                case .none: break
                case .open where !hovering: break
                case .open, .folded:
                    drawChevron(folded: controller.foldState(ofLine: line) == .folded, centerY: y + bounds.height / 2)
                }
            }
            return true
        }
    }
}
