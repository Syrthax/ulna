import AppKit
import UlnaCore
import UlnaLSP

extension NSAttributedString.Key {
    /// The inlay hint drawn after this character: an `InlayLabel`. The same character carries a `.kern` that makes
    /// room for it, so the label moves with the text while typing, until the next refresh replaces it.
    static let ulnaInlayHint = NSAttributedString.Key("UlnaInlayHint")
}

/// What the overlay draws in the gap after a character.
final class InlayLabel: NSObject {
    let text: String
    let width: CGFloat
    init(text: String, width: CGFloat) {
        self.text = text
        self.width = width
    }
}

/// Inlay hints: room is made with kerning on the character before each hint (an attribute-only change, never undo,
/// never the dirty flag, never the saved text), and the overlay draws the label into that room.
extension EditorController {
    static let inlayPadding: CGFloat = 4

    var inlayFont: NSFont { NSFont.systemFont(ofSize: max(theme.font.pointSize - 2, 9)) }

    func applyInlayHints(_ hints: [InlayHint]) {
        guard let storage = textView.textStorage else { return }
        let index = lineIndex
        let length = storage.length
        let text = storage.string as NSString
        storage.beginEditing()
        clearInlayAttributes(in: storage)
        let font = inlayFont
        for hint in hints.prefix(3000) {
            let offset = index.offset(of: hint.position)
            // Room goes after the previous character on the same line; a hint at the start of a line has none.
            guard offset > 0, offset <= length else { continue }
            let previous = text.character(at: offset - 1)
            guard previous != 0x0A, previous != 0x0D else { continue }
            let labelWidth = (hint.label as NSString).size(withAttributes: [.font: font]).width
            let width = ceil(labelWidth + 2 * Self.inlayPadding + (hint.paddingLeft ? 3 : 0) + (hint.paddingRight ? 3 : 0))
            let range = NSRange(location: offset - 1, length: 1)
            storage.addAttribute(.kern, value: width, range: range)
            storage.addAttribute(.ulnaInlayHint, value: InlayLabel(text: hint.label, width: width), range: range)
        }
        storage.endEditing()
        overlay.needsDisplay = true
    }

    func clearInlayHints() {
        guard let storage = textView.textStorage else { return }
        storage.beginEditing()
        clearInlayAttributes(in: storage)
        storage.endEditing()
        overlay.needsDisplay = true
    }

    /// Removes only the runs that carry a hint, so a refresh doesn't re-lay-out the whole file.
    private func clearInlayAttributes(in storage: NSTextStorage) {
        var runs: [NSRange] = []
        storage.enumerateAttribute(.ulnaInlayHint, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil { runs.append(range) }
        }
        for range in runs {
            storage.removeAttribute(.kern, range: range)
            storage.removeAttribute(.ulnaInlayHint, range: range)
        }
    }

    /// Characters typed next to a hint must not inherit its room or label.
    func sanitizedTypingAttributes(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        let spaced = (attributes[.paragraphStyle] as? NSParagraphStyle).map { $0.paragraphSpacingBefore > 0 || $0.paragraphSpacing > 0 } ?? false
        guard attributes[.ulnaInlayHint] != nil || attributes[.kern] != nil || spaced || attributes[.ulnaCodeLens] != nil else { return attributes }
        var clean = attributes
        clean[.ulnaCodeLens] = nil
        clean[.ulnaInlayHint] = nil
        clean[.kern] = nil
        // Room made above a line (code lens, review) belongs to that line, not to text typed after it.
        if spaced { clean[.paragraphStyle] = nil }
        return clean
    }
}

extension DiagnosticOverlayView {
    /// Draws each hint's label, as a soft capsule, into the room kerned after its character.
    func drawInlayHints(_ controller: EditorController, _ layout: NSTextLayoutManager, origin: NSPoint, visible: NSRect) {
        guard let storage = controller.textView.textStorage, storage.length > 0 else { return }
        let textView = controller.textView
        let viewport = textView.visibleRect
        let first = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: max(viewport.minY, origin.y + 1)))
        let last = textView.characterIndexForInsertion(at: NSPoint(x: viewport.maxX, y: viewport.maxY))
        let start = min(max(first - 200, 0), storage.length)
        let end = min(max(last + 200, start), storage.length)
        let font = controller.inlayFont
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        storage.enumerateAttribute(.ulnaInlayHint, in: NSRange(location: start, length: end - start)) { value, range, _ in
            guard let label = value as? InlayLabel else { return }
            for charRange in (0..<range.length).map({ NSRange(location: range.location + $0, length: 1) }) {
                // TextKit reports a kerned character's frame (and the caret after it) part-way into the kern, so
                // measure from where the character starts plus its own unkerned width: the room begins there.
                guard let rect = rects(for: charRange, controller, layout, origin: origin).first else { continue }
                let glyph = (storage.string as NSString).substring(with: charRange) as NSString
                let advance = glyph.size(withAttributes: [.font: controller.theme.font]).width
                let room = NSRect(x: rect.minX + advance, y: rect.minY, width: label.width, height: rect.height)
                guard room.intersects(visible) else { continue }
                let pill = room.insetBy(dx: 2, dy: max((rect.height - font.pointSize - 6) / 2, 1))
                NSColor.labelColor.withAlphaComponent(0.07).setFill()
                NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
                let size = (label.text as NSString).size(withAttributes: attributes)
                (label.text as NSString).draw(
                    at: NSPoint(x: pill.midX - size.width / 2, y: room.midY - size.height / 2), withAttributes: attributes
                )
            }
        }
    }
}
