import AppKit
import UlnaCore
import UlnaLSP

/// A small picture of the whole file beside the editor: each character a sliver in its syntax colour, the
/// visible part shaded, problems and find matches marked. Click or drag to scroll. Reads text and layout only.
final class MinimapView: NSView {
    weak var controller: EditorController?

    static let width: CGFloat = 92
    /// Height of one line and width of one character in the minimap.
    private static let lineHeight: CGFloat = 2
    private static let charWidth: CGFloat = 1.1
    private static let leftPadding: CGFloat = 8
    /// Beyond this, only the visible part's neighbourhood is coloured (lexing a huge file is not worth it).
    private static let maxColumns = 72

    private var hovering = false
    /// Where in the shaded slider the drag started, so the slider doesn't jump under the pointer.
    private var dragGrab: CGFloat?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Since macOS 14 views don't clip by default: without this the background fill covers the editor.
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Token colours for this draw, opaque against the editor background.
    private var palette: [TokenKind: NSColor] = [:]

    private func colour(for kind: TokenKind) -> NSColor {
        if let cached = palette[kind] { return cached }
        let background = controller?.theme.background.usingColorSpace(.deviceRGB) ?? .black
        let colour = blend(SyntaxColors.color(for: kind), background, 0.8)
        palette[kind] = colour
        return colour
    }

    private func blend(_ colour: NSColor, _ background: NSColor, _ amount: CGFloat) -> NSColor {
        let resolved = colour.usingColorSpace(.deviceRGB) ?? colour
        return background.blended(withFraction: amount, of: resolved) ?? resolved
    }

    // MARK: - Geometry

    private struct Geometry {
        /// First line drawn at the top of the minimap, and how far into the minimap's own scroll it is.
        var scroll: CGFloat
        var visible: ClosedRange<Int>
        var lineCount: Int
    }

    private func geometry() -> Geometry? {
        guard let controller else { return nil }
        let index = controller.lineIndex
        let lines = index.lineCount
        let visible = controller.visibleLineRange()
        let total = CGFloat(lines) * Self.lineHeight
        let clip = controller.scrollView.contentView
        let documentHeight = controller.textView.frame.height
        let travel = max(documentHeight - clip.bounds.height, 1)
        let fraction = min(max((clip.bounds.minY + clip.contentInsets.top) / travel, 0), 1)
        // When the minimap is taller than its view, it scrolls along with the editor in proportion.
        let scroll = max(total - bounds.height, 0) * fraction
        return Geometry(scroll: scroll, visible: visible, lineCount: lines)
    }

    private func y(ofLine line: Int, _ geo: Geometry) -> CGFloat { CGFloat(line) * Self.lineHeight - geo.scroll }

    private func line(atY y: CGFloat, _ geo: Geometry) -> Int {
        min(max(Int((y + geo.scroll) / Self.lineHeight), 0), max(geo.lineCount - 1, 0))
    }

    private func sliderRect(_ geo: Geometry) -> NSRect {
        let top = y(ofLine: geo.visible.lowerBound, geo)
        let height = max(CGFloat(geo.visible.count) * Self.lineHeight, 12)
        return NSRect(x: 0, y: top, width: bounds.width, height: height)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let controller, let geo = geometry() else { return }
        let dirty = dirtyRect.intersection(bounds)
        guard !dirty.isEmpty else { return }
        controller.theme.background.setFill()
        dirty.fill()

        let text = controller.textView.string as NSString
        let index = controller.lineIndex
        let first = line(atY: max(dirty.minY, 0), geo)
        let last = line(atY: dirty.maxY, geo)
        guard first <= last else { return }
        let tokens = controller.highlighter?.tokens(forLines: first...last, text: text, index: index)
        let background = controller.theme.background.usingColorSpace(.deviceRGB) ?? .black
        palette = [:]
        let plain = blend(controller.theme.foreground, background, 0.5)
        let tabSize = max(Preferences.tabSize, 1)

        for lineNumber in first...last {
            let range = index.contentRange(ofLine: lineNumber)
            guard range.length > 0, NSMaxRange(range) <= text.length else { continue }
            var chars = [UInt16](repeating: 0, count: min(range.length, 400))
            text.getCharacters(&chars, range: NSRange(location: range.location, length: chars.count))
            let top = y(ofLine: lineNumber, geo)
            // Columns, expanding tabs.
            var columns = [Int](repeating: 0, count: chars.count + 1)
            var column = 0
            for (offset, char) in chars.enumerated() {
                columns[offset] = column
                column += char == 0x09 ? tabSize - column % tabSize : 1
            }
            columns[chars.count] = column
            // The whole line plain first, then coloured tokens over it (untokenized text stays plain). Colours are
            // made opaque against the background so the overdraw doesn't mix them.
            let runs: [(start: Int, end: Int, colour: NSColor)] = [(0, chars.count, plain)] + (tokens?[lineNumber] ?? []).map {
                ($0.start, $0.start + $0.length, colour(for: $0.kind))
            }
            for run in runs {
                let start = min(max(run.start, 0), chars.count), end = min(run.end, chars.count)
                guard start < end else { continue }
                run.colour.setFill()
                // One sliver per run of visible characters (spaces are gaps).
                var runStart: Int?
                for offset in start...end {
                    let blank = offset == end || chars[offset] == 0x20 || chars[offset] == 0x09
                    if !blank, runStart == nil { runStart = offset }
                    if blank, let begin = runStart {
                        let from = min(columns[begin], Self.maxColumns), to = min(columns[offset], Self.maxColumns)
                        if to > from {
                            NSRect(x: Self.leftPadding + CGFloat(from) * Self.charWidth, y: top,
                                   width: CGFloat(to - from) * Self.charWidth, height: Self.lineHeight - 0.4).fill()
                        }
                        runStart = nil
                    }
                }
            }
        }

        drawMarks(controller, geo)

        // The visible part.
        let slider = sliderRect(geo)
        NSColor.labelColor.withAlphaComponent(dragGrab != nil ? 0.16 : (hovering ? 0.12 : 0.07)).setFill()
        slider.fill()
    }

    /// Problems and find matches, as short bars at the right edge.
    private func drawMarks(_ controller: EditorController, _ geo: Geometry) {
        let index = controller.lineIndex
        for diagnostic in controller.overlay.diagnostics {
            let line = min(diagnostic.range.start.line, geo.lineCount - 1)
            let colour: NSColor = diagnostic.severity == .error ? .systemRed : (diagnostic.severity == .warning ? .systemYellow : .systemBlue)
            colour.withAlphaComponent(0.9).setFill()
            NSRect(x: bounds.width - 5, y: y(ofLine: line, geo) - 0.5, width: 3, height: 3).fill()
        }
        NSColor.systemOrange.withAlphaComponent(0.7).setFill()
        for match in controller.overlay.findMatches.ranges.prefix(2000) {
            let line = index.line(containing: index.clamp(match.location))
            NSRect(x: bounds.width - 9, y: y(ofLine: line, geo), width: 3, height: 2).fill()
        }
    }

    // MARK: - Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard let geo = geometry() else { return }
        let point = convert(event.locationInWindow, from: nil)
        let slider = sliderRect(geo)
        if slider.contains(point) {
            dragGrab = point.y - slider.minY
        } else {
            // Jump: centre the clicked line, then keep dragging from the middle of the slider.
            dragGrab = slider.height / 2
            scroll(toSliderTop: point.y - slider.height / 2, geo)
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragGrab, let geo = geometry() else { return }
        let point = convert(event.locationInWindow, from: nil)
        scroll(toSliderTop: point.y - dragGrab, geo)
    }

    override func mouseUp(with event: NSEvent) {
        dragGrab = nil
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        controller?.scrollView.scrollWheel(with: event)
    }

    /// Scrolls the editor so the slider's top lands at `top` (in minimap coordinates).
    private func scroll(toSliderTop top: CGFloat, _ geo: Geometry) {
        guard let controller else { return }
        let target = line(atY: top, geo)
        let clip = controller.scrollView.contentView
        let lineY = controller.yOfLine(target)
        let maxY = max(controller.textView.frame.height - clip.bounds.height + clip.contentInsets.bottom, 0)
        let y = min(max(lineY, 0), maxY) - clip.contentInsets.top
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        controller.scrollView.reflectScrolledClipView(clip)
    }
}
