import AppKit
import UlnaCore
import UlnaHost
import UlnaLSP

extension RGBA {
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

/// Extension decorations (Error Lens, GitLens, highlighters) and code lenses.
///
/// Decorations are drawn by the overlay; text colours go through the syntax highlighter's paint pass (TextKit
/// rendering attributes), so nothing touches the text storage. Code lenses make room above their line with
/// paragraph spacing on the storage, which is an attribute-only change, as review mode does.
extension EditorController {
    func applyExtensionDecorations(_ decorations: [ExtensionDecoration]) {
        guard decorations != extensionDecorations else { return }
        let hadColours = extensionDecorations.contains { $0.style.color != nil }
        extensionDecorations = decorations
        if hadColours || decorations.contains(where: { $0.style.color != nil }) { highlighter?.repaint() }
        overlay.needsDisplay = true
    }

    /// Decoration text colours over `start..<end`, applied after syntax colours.
    func decorationColourRuns(from start: Int, to end: Int) -> [(range: NSRange, color: NSColor)] {
        guard !extensionDecorations.isEmpty else { return [] }
        let index = lineIndex
        return extensionDecorations.compactMap { decoration in
            guard let colour = decoration.style.color else { return nil }
            let range = index.nsRange(of: decoration.range)
            guard range.length > 0, range.location < end, NSMaxRange(range) > start else { return nil }
            return (range, colour.nsColor)
        }
    }

    /// Hover text of decorations covering `position` (markdown).
    func decorationHovers(at position: TextPosition) -> [String] {
        extensionDecorations.compactMap { decoration in
            guard let hover = decoration.hover, !hover.isEmpty,
                  decoration.range.start <= position, position < decoration.range.end else { return nil }
            return hover
        }
    }

    // MARK: - Code lenses

    static let codeLensSpacing: CGFloat = 4

    var codeLensFont: NSFont { NSFont.systemFont(ofSize: max(theme.font.pointSize - 2.5, 9)) }
    var codeLensHeight: CGFloat { ceil(codeLensFont.ascender - codeLensFont.descender + Self.codeLensSpacing) }

    /// Shows lenses above their lines. Each lensed line's first character carries `.ulnaCodeLens` (the line it was
    /// given for) and the paragraph spacing, so the room moves with the text while typing until the next refresh.
    /// Review mode owns paragraph spacing while it's on, so lenses wait.
    func applyCodeLenses(_ lenses: [HostCodeLens]) {
        codeLenses = lenses.sorted { ($0.line, $0.id) < ($1.line, $1.id) }
        guard !isReviewing, let storage = textView.textStorage else { return }
        let starts = lineIndex.lineStarts
        let wanted = Set(codeLenses.map(\.line).filter { starts.indices.contains($0) && starts[$0] < storage.length })
        let current = codeLensMarkers()
        if current.count == wanted.count, current.allSatisfy({ wanted.contains($0.line) && $0.line == $0.tag }) {
            overlay.needsDisplay = true
            return
        }
        storage.beginEditing()
        removeCodeLensMarkers(in: storage)
        for line in wanted {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacingBefore = codeLensHeight
            let range = NSRange(location: starts[line], length: 1)
            storage.addAttribute(.paragraphStyle, value: style, range: range)
            storage.addAttribute(.ulnaCodeLens, value: NSNumber(value: line), range: range)
        }
        storage.endEditing()
        relayoutAfterSpacingChange()
    }

    /// Where lens rooms are now: the current line of each marker, and the line it was made for.
    func codeLensMarkers() -> [(line: Int, tag: Int)] {
        guard let storage = textView.textStorage, storage.length > 0 else { return [] }
        let index = lineIndex
        var found: [(line: Int, tag: Int)] = []
        storage.enumerateAttribute(.ulnaCodeLens, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let tag = (value as? NSNumber)?.intValue else { return }
            let line = index.line(containing: range.location)
            // Only a marker still at the start of its line is a lens room (an edit may have moved it inside).
            if index.lineStarts.indices.contains(line), index.lineStarts[line] == range.location { found.append((line, tag)) }
        }
        return found
    }

    private func removeCodeLensMarkers(in storage: NSTextStorage) {
        var runs: [NSRange] = []
        storage.enumerateAttribute(.ulnaCodeLens, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { runs.append(range) }
        }
        for range in runs {
            storage.removeAttribute(.ulnaCodeLens, range: range)
            storage.removeAttribute(.paragraphStyle, range: range)
        }
    }

    /// Review mode cleared every paragraph style: forget the markers too.
    func resetCodeLensSpacing() {
        guard let storage = textView.textStorage else { return }
        storage.removeAttribute(.ulnaCodeLens, range: NSRange(location: 0, length: storage.length))
    }
}

extension NSAttributedString.Key {
    /// On the first character of a line with code lenses above it: the line number the lenses were given for.
    static let ulnaCodeLens = NSAttributedString.Key("UlnaCodeLens")
}

extension DiagnosticOverlayView {
    /// Backgrounds, borders, underlines, dimming, and text after a line (Error Lens' messages).
    func drawExtensionDecorations(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        lineTrailingX = [:]
        let decorations = controller.extensionDecorations
        guard !decorations.isEmpty else { return }
        let index = controller.lineIndex
        let textView = controller.textView
        let length = (textView.string as NSString).length
        let firstOffset = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: max(visible.minY, origin.y + 1)))
        let lastOffset = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: visible.maxY))
        let firstLine = max(index.line(containing: min(firstOffset, length)) - 1, 0)
        let lastLine = index.line(containing: min(lastOffset, length)) + 1
        let font = controller.theme.font
        let characterWidth = ("M" as NSString).size(withAttributes: [.font: font]).width
        let width = max(bounds.width, textView.bounds.width)

        for decoration in decorations.prefix(5000) where decoration.range.end.line >= firstLine && decoration.range.start.line <= lastLine {
            let style = decoration.style
            var range = index.nsRange(of: decoration.range)
            var rects: [NSRect]
            // Past the end of the text: the extension hasn't caught up with an edit yet.
            guard decoration.range.end.line < index.lineCount else { continue }
            if style.isWholeLine {
                let startLine = decoration.range.start.line
                let endLine = decoration.range.end.line
                let first = index.contentRange(ofLine: startLine)
                let last = index.contentRange(ofLine: endLine)
                range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
                let lineRects = self.rects(for: NSRange(location: range.location, length: max(range.length, 1)), controller, layout, origin: origin)
                guard let top = lineRects.first, let bottom = lineRects.last else { continue }
                rects = [NSRect(x: 0, y: top.minY, width: width, height: bottom.maxY - top.minY)]
            } else {
                rects = range.length > 0 ? self.rects(for: range, controller, layout, origin: origin) : []
            }
            rects = rects.filter { $0.intersects(visible.insetBy(dx: 0, dy: -4)) }
            if !rects.isEmpty { drawRangeStyle(style, rects: rects, background: controller.theme.background) }
            if let after = decoration.after, !after.isEmpty {
                drawAfter(after, decoration: decoration, controller, layout, origin: origin, visible: visible, characterWidth: characterWidth)
            }
        }
    }

    private func drawRangeStyle(_ style: DecorationStyle, rects: [NSRect], background: NSColor) {
        for rect in rects {
            let box = rect.insetBy(dx: 0, dy: 0.5)
            let path = style.borderRadius > 0
                ? NSBezierPath(roundedRect: box, xRadius: style.borderRadius, yRadius: style.borderRadius)
                : NSBezierPath(rect: box)
            if let fill = style.backgroundColor {
                fill.nsColor.setFill()
                path.fill()
            }
            if let opacity = style.opacity, opacity < 1 {
                // Dim by laying the editor background over the text.
                background.withAlphaComponent(CGFloat(1 - max(opacity, 0)) * 0.85).setFill()
                rect.fill()
            }
            if style.borderWidth > 0, let colour = style.borderColor {
                colour.nsColor.setStroke()
                path.lineWidth = CGFloat(min(style.borderWidth, 3))
                switch style.borderStyle {
                case .dashed: path.setLineDash([3, 2], count: 2, phase: 0)
                case .dotted: path.setLineDash([1, 2], count: 2, phase: 0)
                default: break
                }
                path.stroke()
            }
            if let underline = style.underline {
                (style.underlineColor ?? style.color ?? style.borderColor ?? RGBA(red: 0.5, green: 0.5, blue: 0.5)).nsColor.setStroke()
                let y = rect.maxY - 1.5
                if underline == .wavy {
                    Self.squiggle(from: rect.minX, to: rect.maxX, y: y)
                } else {
                    let line = NSBezierPath()
                    line.move(to: NSPoint(x: rect.minX, y: y))
                    line.line(to: NSPoint(x: rect.maxX, y: y))
                    line.lineWidth = 1
                    if underline == .dashed { line.setLineDash([3, 2], count: 2, phase: 0) }
                    if underline == .dotted { line.setLineDash([1, 2], count: 2, phase: 0) }
                    line.stroke()
                }
            }
            if style.strikethrough {
                (style.color ?? RGBA(red: 0.6, green: 0.6, blue: 0.6)).nsColor.setStroke()
                let line = NSBezierPath()
                line.move(to: NSPoint(x: rect.minX, y: rect.midY))
                line.line(to: NSPoint(x: rect.maxX, y: rect.midY))
                line.lineWidth = 1
                line.stroke()
            }
        }
    }

    /// `after` text is drawn where there is room for it: after the end of the line. (Text after a range in the
    /// middle of a line would cover code, so it is left out.)
    private func drawAfter(
        _ after: DecorationAttachment, decoration: ExtensionDecoration, _ controller: EditorController, _ layout: NSTextLayoutManager,
        origin: NSPoint, visible: NSRect, characterWidth: CGFloat
    ) {
        let index = controller.lineIndex
        let line = decoration.range.end.line
        guard line >= 0, line < index.lineCount else { return }
        let content = index.contentRange(ofLine: line)
        let endOffset = decoration.style.isWholeLine ? NSMaxRange(content) : index.offset(of: decoration.range.end)
        let trailing = (controller.textView.string as NSString).substring(with: NSRange(
            location: min(endOffset, NSMaxRange(content)), length: max(NSMaxRange(content) - endOffset, 0)
        ))
        guard trailing.allSatisfy({ $0 == " " || $0 == "\t" }) else { return }
        let end = NSRange(location: NSMaxRange(content), length: 0)
        guard let anchor = rects(for: end, controller, layout, origin: origin).last
                ?? rects(for: content, controller, layout, origin: origin).last else { return }
        guard anchor.intersects(visible.insetBy(dx: -10_000, dy: -4)) else { return }
        let base = controller.theme.font
        var font = base
        if after.bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        if after.italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        let colour = (after.color ?? RGBA(red: 0.55, green: 0.55, blue: 0.55)).nsColor
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour]
        let text = (after.contentText ?? "") as NSString
        let size = text.size(withAttributes: attributes)
        let margin = after.margin?.points(characterWidth: Double(characterWidth), fontSize: Double(base.pointSize)) ?? 0
        let x = max(anchor.maxX, lineTrailingX[line] ?? 0) + CGFloat(margin)
        let available = max(bounds.width, controller.textView.bounds.width) - x - 8
        guard available > 20 else { return }
        let rect = NSRect(x: x, y: anchor.midY - size.height / 2, width: min(size.width, available), height: size.height)
        if let fill = after.backgroundColor {
            fill.nsColor.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: 0), xRadius: 3, yRadius: 3).fill()
        }
        if let border = after.borderColor {
            border.nsColor.setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: -3, dy: 0), xRadius: 3, yRadius: 3).stroke()
        }
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
        lineTrailingX[line] = rect.maxX + 6
    }

    // MARK: - Code lenses

    /// "3 references | Run test" in the room above each line; clicks go through `codeLensAction(at:)`.
    func drawCodeLenses(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        codeLensLabels = []
        guard !controller.codeLenses.isEmpty else { return }
        let index = controller.lineIndex
        let text = controller.textView.string as NSString
        let font = controller.codeLensFont
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        let separator = "  |  " as NSString
        let separatorWidth = separator.size(withAttributes: attributes).width
        let byLine = Dictionary(grouping: controller.codeLenses, by: \.line)
        for marker in controller.codeLensMarkers() where marker.line < index.lineCount {
            let line = marker.line
            guard let lenses = byLine[marker.tag] else { continue }
            let content = index.contentRange(ofLine: line)
            // Line up with the line's first non-blank character.
            var first = content.location
            while first < NSMaxRange(content), text.character(at: first) == 0x20 || text.character(at: first) == 0x09 { first += 1 }
            let probe = NSRange(location: first, length: first < NSMaxRange(content) ? 1 : 0)
            guard let lineRect = rects(for: probe, controller, layout, origin: origin).first else { continue }
            let height = controller.codeLensHeight
            let top = lineRect.minY - height
            guard NSRect(x: 0, y: top, width: bounds.width, height: height).intersects(visible) else { continue }
            var x = lineRect.minX
            for (position, lens) in lenses.enumerated() {
                if position > 0 {
                    separator.draw(at: NSPoint(x: x, y: top + 1), withAttributes: attributes)
                    x += separatorWidth
                }
                let label = lens.title as NSString
                let size = label.size(withAttributes: attributes)
                let rect = NSRect(x: x, y: top + 1, width: size.width, height: size.height)
                let hovered = hoveredCodeLens == lens.id
                var drawn = attributes
                if hovered {
                    drawn[.foregroundColor] = NSColor.linkColor
                    drawn[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                label.draw(at: rect.origin, withAttributes: drawn)
                codeLensLabels.append((rect, lens))
                x += size.width
            }
        }
    }

    func codeLensAction(at point: NSPoint) -> HostCodeLens? {
        codeLensLabels.first { $0.rect.insetBy(dx: -2, dy: -2).contains(point) }?.lens
    }
}
