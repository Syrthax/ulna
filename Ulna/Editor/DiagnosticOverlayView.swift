import AppKit
import UlnaCore
import UlnaHost
import UlnaLSP

/// Draws wavy squiggles under diagnostic ranges, on top of the text view. Purely visual: it reads layout
/// geometry and never mutates text, attributes, or layout. Clicks pass through to the text view.
final class DiagnosticOverlayView: NSView {
    weak var controller: EditorController?
    var diagnostics: [Diagnostic] = [] { didSet { needsDisplay = true } }
    /// Find-in-file matches, drawn here rather than as text attributes: attributes go stale under edits in TextKit 2.
    var findMatches: (ranges: [NSRange], current: Int?) = ([], nil) { didSet { needsDisplay = true } }
    /// The bracket pair at the caret, and every selection when there is more than one (extra cursors).
    private var bracketRanges: [NSRange] = []
    private var multiSelections: [NSRange] = []
    /// Where each fold's "⋯" marker was last drawn, for clicks.
    private var foldMarkers: [(rect: NSRect, index: Int)] = []
    /// Where each "Accept Current / Incoming / Both" label was last drawn, for clicks.
    private var conflictLabels: [(rect: NSRect, block: ConflictBlock, resolution: ConflictBlock.Resolution)] = []
    /// Where text after each line ends (decorations), so blame and later decorations go after it.
    var lineTrailingX: [Int: CGFloat] = [:]
    /// Where each code lens was last drawn, for clicks; the one under the pointer is drawn as a link.
    var codeLensLabels: [(rect: NSRect, lens: HostCodeLens)] = []
    var hoveredCodeLens: Int? { didSet { if hoveredCodeLens != oldValue { needsDisplay = true } } }

    func conflictAction(at point: NSPoint) -> (block: ConflictBlock, resolution: ConflictBlock.Resolution)? {
        conflictLabels.first { $0.rect.insetBy(dx: -2, dy: -2).contains(point) }.map { ($0.block, $0.resolution) }
    }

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
        drawExecutionLine(controller, layoutManager, origin: origin, visible: visible)
        drawConflicts(controller, layoutManager, origin: origin, visible: visible)
        drawReview(controller, layoutManager, origin: origin, visible: visible)
        drawFindMatches(controller, layoutManager, origin: origin, visible: visible)
        drawSelections(controller, layoutManager, origin: origin, visible: visible)
        drawBrackets(controller, layoutManager, origin: origin, visible: visible)
        drawFoldMarkers(controller, layoutManager, origin: origin, visible: visible)
        drawExtensionDecorations(controller, layoutManager, origin: origin, visible: visible)
        drawCodeLenses(controller, layoutManager, origin: origin, visible: visible)
        drawBlame(controller, layoutManager, origin: origin, visible: visible)
        drawInlayHints(controller, layoutManager, origin: origin, visible: visible)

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

    // MARK: - Debugger

    /// The line the debugger is paused on, tinted across the whole width.
    private func drawExecutionLine(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        guard let line = controller.executionLine else { return }
        let index = controller.lineIndex
        guard line < index.lineCount else { return }
        let content = index.contentRange(ofLine: line)
        let range = NSRange(location: content.location, length: max(content.length, 1))
        let lineRects = rects(for: index.clamp(range), controller, layout, origin: origin)
        guard let top = lineRects.first, let bottom = lineRects.last else { return }
        let rect = NSRect(x: 0, y: top.minY, width: max(bounds.width, controller.textView.bounds.width), height: bottom.maxY - top.minY)
        guard rect.intersects(visible) else { return }
        NSColor.systemGreen.withAlphaComponent(0.16).setFill()
        rect.fill()
    }

    // MARK: - Blame

    /// "Author, 3 days ago • summary" after the caret line's text, in a faint colour.
    private func drawBlame(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        guard let blame = controller.blameAnnotation else { return }
        let index = controller.lineIndex
        guard blame.line < index.lineCount else { return }
        let content = index.contentRange(ofLine: blame.line)
        let end = NSRange(location: NSMaxRange(content), length: 0)
        guard let anchor = rects(for: end, controller, layout, origin: origin).last
                ?? rects(for: content, controller, layout, origin: origin).last else { return }
        let font = NSFont.systemFont(ofSize: max(controller.theme.font.pointSize - 1.5, 9))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
        let text = blame.text as NSString
        let size = text.size(withAttributes: attributes)
        let x = max(anchor.maxX + 28, (lineTrailingX[blame.line] ?? 0) + 16)
        let available = bounds.width - x - 12
        guard available > 60 else { return }
        let rect = NSRect(x: x, y: anchor.midY - size.height / 2, width: min(size.width, available), height: size.height)
        guard rect.intersects(visible) else { return }
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    // MARK: - Find

    private func drawFindMatches(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        guard !findMatches.ranges.isEmpty else { return }
        let length = (controller.textView.string as NSString).length
        for (index, range) in findMatches.ranges.enumerated() where NSMaxRange(range) <= length {
            let isCurrent = index == findMatches.current
            (isCurrent ? NSColor.systemOrange.withAlphaComponent(0.5) : NSColor.systemYellow.withAlphaComponent(0.35)).setFill()
            for rect in rects(for: range, controller, layout, origin: origin) where rect.intersects(visible) {
                NSBezierPath(roundedRect: rect.insetBy(dx: -0.5, dy: 1), xRadius: 2, yRadius: 2).fill()
            }
        }
    }

    // MARK: - Brackets, extra cursors, folds

    func rects(for range: NSRange, _ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint) -> [NSRect] {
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

    // MARK: - Merge conflicts

    /// Tints the two sides of each conflict near the viewport and adds "Accept …" links on the opening marker line.
    private func drawConflicts(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        conflictLabels = []
        guard !controller.conflicts.isEmpty else { return }
        let textView = controller.textView
        let index = controller.lineIndex
        let starts = index.lineStarts
        let length = (textView.string as NSString).length
        let firstOffset = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: max(visible.minY, origin.y + 1)))
        let lastOffset = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: visible.maxY))
        let firstLine = index.line(containing: min(firstOffset, length))
        let lastLine = index.line(containing: min(lastOffset, length))
        let right = (textView.enclosingScrollView?.contentView.bounds.maxX ?? bounds.maxX) - 12

        func lineRect(_ line: Int) -> NSRect? {
            guard starts.indices.contains(line) else { return nil }
            let end = line + 1 < starts.count ? starts[line + 1] - 1 : length
            let range = NSRange(location: starts[line], length: max(end - starts[line], 1))
            return rects(for: range, controller, layout, origin: origin).first
        }
        func band(_ top: CGFloat, _ bottom: CGFloat, _ color: NSColor) {
            guard bottom > top else { return }
            color.setFill()
            NSRect(x: 0, y: top, width: max(bounds.width, right + 12), height: bottom - top).fill()
        }

        for block in controller.conflicts.prefix(200) where block.end >= firstLine - 1 && block.start <= lastLine + 1 {
            guard let open = lineRect(block.start), let separator = lineRect(block.separator), let close = lineRect(block.end) else { continue }
            let baseRect = block.base.flatMap(lineRect)
            let marker = NSColor.secondaryLabelColor.withAlphaComponent(0.16)
            band(open.minY, open.maxY, marker)
            band(open.maxY, (baseRect ?? separator).minY, NSColor.systemGreen.withAlphaComponent(0.13))
            if let baseRect {
                band(baseRect.minY, baseRect.maxY, marker)
                band(baseRect.maxY, separator.minY, NSColor.secondaryLabelColor.withAlphaComponent(0.08))
            }
            band(separator.minY, separator.maxY, marker)
            band(separator.maxY, close.minY, NSColor.systemBlue.withAlphaComponent(0.13))
            band(close.minY, close.maxY, marker)

            // Right-aligned links on the opening marker line, drawn right to left.
            let entries: [(String, ConflictBlock.Resolution)] = [("Accept Both", .both), ("Accept Incoming", .incoming), ("Accept Current", .current)]
            let font = NSFont.systemFont(ofSize: 11, weight: .medium)
            let link: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.controlAccentColor]
            let divider: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
            var x = right
            for (position, entry) in entries.enumerated() {
                let label = entry.0 as NSString
                let size = label.size(withAttributes: link)
                x -= size.width
                let rect = NSRect(x: x, y: open.midY - size.height / 2, width: size.width, height: size.height)
                label.draw(at: rect.origin, withAttributes: link)
                conflictLabels.append((rect, block, entry.1))
                if position < entries.count - 1 {
                    let bar = " | " as NSString
                    let barWidth = bar.size(withAttributes: divider).width
                    x -= barWidth
                    bar.draw(at: NSPoint(x: x, y: rect.minY), withAttributes: divider)
                }
            }
        }
    }

    // MARK: - Changes from disk

    /// Green over lines that arrived, red (with the old text) in the room reserved where lines were removed.
    private func drawReview(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        guard !controller.reviewRegions.isEmpty else { return }
        let textView = controller.textView
        let index = controller.lineIndex
        let starts = index.lineStarts
        let length = (textView.string as NSString).length
        // Which lines are on screen comes from the viewport, not from `visible`: that is only the dirty rect, which
        // for a caret blink is a few points tall and would skip every region.
        let viewport = textView.visibleRect
        let firstOffset = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: max(viewport.minY, origin.y + 1)))
        let lastOffset = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: viewport.maxY))
        let firstLine = index.line(containing: min(firstOffset, length)) - 1
        let lastLine = index.line(containing: min(lastOffset, length)) + 1
        let width = max(bounds.width, textView.bounds.width)
        let height = controller.reviewLineHeight

        func lineRect(_ line: Int) -> NSRect? {
            guard starts.indices.contains(line) else { return nil }
            let end = line + 1 < starts.count ? starts[line + 1] - 1 : length
            let range = NSRange(location: starts[line], length: max(end - starts[line], 1))
            // The reserved spacing invalidates layout; segment frames of unlaid-out text come back empty or stale.
            if let textRange = controller.textRange(for: range) { layout.ensureLayout(for: textRange) }
            return rects(for: range, controller, layout, origin: origin).first
        }

        let removedFont = controller.theme.font
        let removed: [NSAttributedString.Key: Any] = [.font: removedFont, .foregroundColor: NSColor.systemRed]
        for region in controller.reviewRegions.prefix(500) {
            let span = region.lines
            if !span.isEmpty, span.upperBound >= firstLine, span.lowerBound <= lastLine {
                let first = max(span.lowerBound, firstLine)
                let last = min(span.upperBound - 1, lastLine)
                if first <= last, let top = lineRect(first), let bottom = lineRect(last) {
                    NSColor.systemGreen.withAlphaComponent(0.16).setFill()
                    NSRect(x: 0, y: top.minY, width: width, height: bottom.maxY - top.minY).fill()
                    NSColor.systemGreen.setFill()
                    NSRect(x: 0, y: top.minY, width: 2, height: bottom.maxY - top.minY).fill()
                }
            }
            guard let gap = controller.reviewGap(for: region), gap.line >= firstLine, gap.line <= lastLine,
                  let anchor = lineRect(gap.line) else { continue }
            let rows = EditorController.reviewRows(for: region)
            let top = gap.above ? anchor.minY - height * CGFloat(rows) : anchor.maxY
            let box = NSRect(x: 0, y: top, width: width, height: height * CGFloat(rows))
            NSColor.systemRed.withAlphaComponent(0.14).setFill()
            box.fill()
            NSColor.systemRed.setFill()
            NSRect(x: 0, y: box.minY, width: 2, height: box.height).fill()
            let shown = region.oldLines.prefix(EditorController.reviewLineCap)
            for (row, line) in shown.enumerated() {
                let rowTop = box.minY + height * CGFloat(row)
                guard rowTop + height >= visible.minY, rowTop <= visible.maxY else { continue }
                let text = line.replacingOccurrences(of: "\t", with: String(repeating: " ", count: Preferences.tabSize)) as NSString
                text.draw(at: NSPoint(x: origin.x + 5, y: rowTop), withAttributes: removed)
            }
            if region.removedCount > EditorController.reviewLineCap {
                let more = "… \(region.removedCount - EditorController.reviewLineCap) more removed lines" as NSString
                more.draw(at: NSPoint(x: origin.x + 5, y: box.maxY - height), withAttributes: [
                    .font: removedFont, .foregroundColor: NSColor.systemRed.withAlphaComponent(0.7),
                ])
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

    static func squiggle(from start: CGFloat, to end: CGFloat, y: CGFloat) {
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
