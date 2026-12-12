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
    override var requiredThickness: CGFloat { ruleThickness }

    /// Widens the gutter as the number of digits grows.
    func updateThickness(lineCount: Int) {
        let digits = max(String(lineCount).count, 2)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let wanted = ceil(CGFloat(digits) * digitWidth + 24)
        if abs(wanted - ruleThickness) > 0.5 { ruleThickness = wanted }
    }

    private var numberFont: NSFont {
        .monospacedDigitSystemFont(ofSize: max(theme.font.pointSize - 1, 9), weight: .regular)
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
                // Only label the first visual line of each logical line (skip soft-wrapped continuations).
                guard index.lineStarts.indices.contains(line), index.lineStarts[line] == offset else { continue }

                let bounds = lineFragment.typographicBounds
                let yInText = frame.minY + bounds.minY + origin.y
                let y = convert(NSPoint(x: 0, y: yInText), from: textView).y
                let label = "\(line + 1)" as NSString
                let attributes = line == caretLine ? active : normal
                let size = label.size(withAttributes: attributes)
                let baselineOffset = (bounds.height - size.height) / 2
                label.draw(
                    at: NSPoint(x: ruleThickness - size.width - 12, y: y + baselineOffset),
                    withAttributes: attributes
                )
            }
            return true
        }
    }
}
