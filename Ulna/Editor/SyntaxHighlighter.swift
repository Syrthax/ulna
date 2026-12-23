import AppKit
import UlnaCore

/// Colours the visible part of a document with TextKit 2 rendering attributes. These are drawing-only — they
/// never touch the text storage, so highlighting can't dirty the document, disturb undo, or race with typing.
///
/// Lexer states come from `LineStateCache`: ordinary typing re-lexes one or two lines whatever the file size,
/// and only lines up to the viewport are ever lexed (a jump to the end of a huge file continues in slices).
@MainActor
final class SyntaxHighlighter {
    private let tokenizer: SyntaxTokenizer
    private weak var controller: EditorController?
    /// Per-line lexer states, maintained incrementally (tested against full re-lexing in UlnaCoreTests).
    private var cache: LineStateCache
    private let margin = 40
    /// Lines lexed per main-thread slice.
    private let sliceBudget = 1500
    private var continuation: Task<Void, Never>?
    /// Lines that currently carry colours. Repainted when the viewport moves outside them or text changes.
    private var painted: ClosedRange<Int>?
    /// The last edit's line and the old state just below it, to tell whether colours changed beyond that line.
    private var pendingEdit: (line: Int, stateBelow: LexState?)?

    init(language: LanguageID, controller: EditorController) {
        tokenizer = SyntaxTokenizer(language: language)
        cache = LineStateCache(tokenizer: tokenizer)
        self.controller = controller
    }

    var isEnabled: Bool { !tokenizer.isPlain }

    /// Called before an edit replaces `range` with `replacement` (the line index still describes the old text).
    func willReplace(_ range: NSRange, with replacement: String) {
        guard isEnabled, let controller else { return }
        let index = controller.lineIndex
        let safe = index.clamp(range)
        let editLine = index.line(containing: safe.location)
        let below = editLine + 1 < cache.validCount ? cache.state(at: editLine + 1) : nil
        pendingEdit = pendingEdit.map { (min($0.line, editLine), nil) } ?? (editLine, below)
        cache.willEdit(
            line: editLine,
            removedLines: index.line(containing: NSMaxRange(safe)) - editLine,
            addedLines: LineIndex(replacement as NSString).lineCount - 1
        )
        painted = nil
    }

    /// Paint the visible lines again (decoration colours changed).
    func repaint() {
        painted = nil
        highlightVisible()
    }

    func invalidateAll() {
        cache.reset()
        painted = nil
        pendingEdit = nil
        continuation?.cancel()
    }

    /// Colour the lines on screen (plus a margin). Cheap when nothing changed.
    func highlightVisible() {
        guard isEnabled, let controller else { return }
        let index = controller.lineIndex
        let visible = visibleLines(in: controller, index: index)
        if let painted, painted.contains(visible.lowerBound), painted.contains(visible.upperBound) { return }
        let first = max(0, visible.lowerBound - margin)
        let last = min(index.lineCount - 1, visible.upperBound + margin)
        let text = controller.textView.string as NSString
        let done = cache.ensure(through: last, lineCount: index.lineCount, budget: sliceBudget) {
            self.characters(of: $0, text: text, index: index)
        }
        let known = min(last, cache.validCount - 1)
        if known >= first {
            paint(lines: first...known, text: text, index: index, controller: controller)
            redrawBelowEdit(through: known, index: index)
        }
        painted = done ? first...last : nil
        continuation?.cancel()
        if !done {
            // Keep typing and scrolling responsive: finish lexing in later run-loop turns.
            continuation = Task { [weak self] in
                await Task.yield()
                guard !Task.isCancelled else { return }
                self?.highlightVisible()
            }
        }
    }

    private func paint(lines: ClosedRange<Int>, text: NSString, index: LineIndex, controller: EditorController) {
        guard let layoutManager = controller.textView.textLayoutManager else { return }
        let start = index.contentRange(ofLine: lines.lowerBound).location
        let end = NSMaxRange(index.contentRange(ofLine: lines.upperBound))
        if let whole = controller.textRange(for: NSRange(location: start, length: end - start)) {
            layoutManager.removeRenderingAttribute(.foregroundColor, for: whole)
        }
        for line in lines {
            let lineStart = index.contentRange(ofLine: line).location
            var state = cache.state(at: line)
            for token in tokenizer.tokenize(characters(of: line, text: text, index: index), state: &state) {
                guard let range = controller.textRange(for: NSRange(location: lineStart + token.start, length: token.length))
                else { continue }
                layoutManager.addRenderingAttribute(.foregroundColor, value: SyntaxColors.color(for: token.kind), for: range)
            }
        }
        // Extension decorations that colour text win over syntax colours, as in VS Code.
        for run in controller.decorationColourRuns(from: start, to: end) {
            guard let range = controller.textRange(for: NSIntersectionRange(run.range, NSRange(location: start, length: end - start))) else { continue }
            layoutManager.addRenderingAttribute(.foregroundColor, value: run.color, for: range)
        }
    }

    /// TextKit 2 redraws the edited paragraph by itself, but not lines whose colours changed only because the
    /// state flowing into them did (an opened or closed comment). Redraw those, after the edit's own layout pass.
    private func redrawBelowEdit(through last: Int, index: LineIndex) {
        guard let edit = pendingEdit else { return }
        pendingEdit = nil
        let next = edit.line + 1
        guard next <= last, next < cache.validCount else { return }
        if let old = edit.stateBelow, old == cache.state(at: next) { return }
        DispatchQueue.main.async { [weak self] in
            guard let controller = self?.controller, let layoutManager = controller.textView.textLayoutManager else { return }
            let index = controller.lineIndex
            guard next < index.lineCount else { return }
            let start = index.contentRange(ofLine: next).location
            let end = NSMaxRange(index.contentRange(ofLine: min(last, index.lineCount - 1)))
            guard end >= start, let range = controller.textRange(for: NSRange(location: start, length: end - start)) else { return }
            layoutManager.invalidateLayout(for: range)
            layoutManager.textViewportLayoutController.layoutViewport()
            // TextKit 2 draws each line in its own fragment view; those keep their old drawing until told otherwise.
            Self.markNeedsDisplay(controller.textView)
        }
    }

    private static func markNeedsDisplay(_ view: NSView, depth: Int = 0) {
        view.needsDisplay = true
        guard depth < 3 else { return }
        for subview in view.subviews { markNeedsDisplay(subview, depth: depth + 1) }
    }

    /// Tokens for the minimap's lines, lexing forward from the last known state within the usual time budget.
    /// nil when there is no grammar or the lines aren't reached yet (drawn plain, coloured on a later pass).
    func tokens(forLines lines: ClosedRange<Int>, text: NSString, index: LineIndex) -> [Int: [SyntaxToken]]? {
        guard isEnabled else { return nil }
        guard cache.ensure(through: lines.upperBound, lineCount: index.lineCount, budget: sliceBudget * 4, text: {
            self.characters(of: $0, text: text, index: index)
        }) else { return nil }
        var result: [Int: [SyntaxToken]] = [:]
        for line in lines {
            var state = cache.state(at: line)
            result[line] = tokenizer.tokenize(characters(of: line, text: text, index: index), state: &state)
        }
        return result
    }

    /// Whether `offset` is inside a comment or string, from the real lexer (multi-line comments included).
    /// nil when unknown (no grammar, or the line's state isn't computed yet).
    func isInCommentOrString(at offset: Int) -> Bool? {
        guard isEnabled, let controller else { return nil }
        let index = controller.lineIndex
        let line = index.line(containing: index.clamp(offset))
        let text = controller.textView.string as NSString
        guard cache.ensure(through: line, lineCount: index.lineCount, budget: sliceBudget, text: {
            self.characters(of: $0, text: text, index: index)
        }) else { return nil }
        let chars = characters(of: line, text: text, index: index)
        let column = offset - index.contentRange(ofLine: line).location
        var state = cache.state(at: line)
        let quotes: Set<UInt16> = [0x22, 0x27, 0x60]
        for token in tokenizer.tokenize(chars, state: &state) {
            let end = token.start + token.length
            guard token.start < column, column <= end else { continue }
            switch token.kind {
            case .comment:
                // Just after a closing `*/` or `-->` is outside.
                let closed = end == column && end >= 2 && chars[end - 1] == 0x2F && chars[end - 2] == 0x2A
                    || end == column && end >= 3 && chars[end - 1] == 0x3E && chars[end - 2] == 0x2D
                return !closed
            case .string, .escape:
                // Just after a closing quote is outside; after an opening quote (or inside) is inside.
                return column < end || token.length == 1 || !quotes.contains(chars[end - 1])
            default:
                return false
            }
        }
        return false
    }

    /// Lines TextKit 2 has laid out for the viewport. Capped, so a bad answer can never mean lexing the whole file.
    private func visibleLines(in controller: EditorController, index: LineIndex) -> ClosedRange<Int> {
        let fallback = 0...min(index.lineCount - 1, 120)
        guard controller.textView.window != nil,
              let layoutManager = controller.textView.textLayoutManager,
              let content = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange else { return fallback }
        let documentStart = content.documentRange.location
        let start = index.clamp(content.offset(from: documentStart, to: viewport.location))
        let end = index.clamp(content.offset(from: documentStart, to: viewport.endLocation))
        let firstLine = index.line(containing: start)
        let lastLine = index.line(containing: end)
        return firstLine...min(max(firstLine, lastLine), firstLine + 300)
    }

    private func characters(of line: Int, text: NSString, index: LineIndex) -> [UInt16] {
        let range = index.contentRange(ofLine: line)
        guard range.length > 0, NSMaxRange(range) <= text.length else { return [] }
        var buffer = [UInt16](repeating: 0, count: range.length)
        text.getCharacters(&buffer, range: range)
        return buffer
    }
}

/// VS Code Dark Modern / Light Modern token colours (dynamic, so they follow the appearance).
@MainActor
enum SyntaxColors {
    static func color(for kind: TokenKind) -> NSColor { ThemeStore.shared.tokenColor(kind) ?? table[kind] ?? .textColor }

    private static let table: [TokenKind: NSColor] = {
        let pairs: [TokenKind: (light: UInt32, dark: UInt32)] = [
            .keyword: (0x0000FF, 0x569CD6),
            .control: (0xAF00DB, 0xC586C0),
            .type: (0x267F99, 0x4EC9B0),
            .function: (0x795E26, 0xDCDCAA),
            .string: (0xA31515, 0xCE9178),
            .escape: (0xEE0000, 0xD7BA7D),
            .number: (0x098658, 0xB5CEA8),
            .comment: (0x008000, 0x6A9955),
            .preprocessor: (0xAF00DB, 0xC586C0),
            .constant: (0x0000FF, 0x569CD6),
            .constantName: (0x0070C1, 0x4FC1FF),
            .variable: (0x001080, 0x9CDCFE),
            .property: (0x001080, 0x9CDCFE),
            .tag: (0x800000, 0x569CD6),
            .attribute: (0xE50000, 0x9CDCFE),
            .selector: (0x800000, 0xD7BA7D),
            .punctuation: (0x800000, 0x808080),
            .regex: (0x811F3F, 0xD16969),
            .heading: (0x800000, 0x569CD6),
            .link: (0x0451A5, 0x4FC1FF),
        ]
        return pairs.mapValues { NSColor.dynamic(light: $0.light, dark: $0.dark) }
    }()
}
