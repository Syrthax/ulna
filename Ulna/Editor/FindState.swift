import AppKit
import Observation
import UlnaCore

/// In-file search: the query, the matches in the active editor, and which one is current.
@MainActor
@Observable
final class FindState {
    static let maxMatches = 5_000

    var isVisible = false
    var query = ""
    var caseSensitive = false
    var wholeWord = false
    var useRegex = false
    var replaceText = ""
    /// The replace row is open.
    var isReplaceVisible = false
    /// Why the query can't be searched (a malformed regex), shown instead of the match count.
    private(set) var error: String?
    /// Bumped to pull keyboard focus into the find field.
    private(set) var focusToken = 0
    private(set) var matchCount = 0
    /// One-based index of the current match, 0 when there is none.
    private(set) var currentIndex = 0

    @ObservationIgnored private var ranges: [NSRange] = []
    @ObservationIgnored private weak var highlighted: EditorController?

    func show(prefill: String? = nil) {
        if let prefill, !prefill.isEmpty, !prefill.contains("\n") { query = prefill }
        isVisible = true
        focusToken += 1
    }

    var options: SearchOptions { SearchOptions(caseSensitive: caseSensitive, wholeWord: wholeWord, regex: useRegex) }

    func hide() {
        isVisible = false
        error = nil
        clearHighlights()
        ranges = []
        matchCount = 0
        currentIndex = 0
    }

    /// Re-runs the search in `editor`, selecting the first match at or after the caret.
    func search(in editor: EditorController?, selectFromCaret: Bool = true) {
        clearHighlights()
        error = nil
        guard let editor, isVisible, !query.isEmpty else {
            ranges = []
            matchCount = 0
            currentIndex = 0
            return
        }
        let text = editor.textView.string as NSString
        let searcher: TextSearcher
        do {
            searcher = try TextSearcher(query: query, options: options)
        } catch {
            self.error = (error as? SearchError)?.errorDescription ?? "Invalid search"
            ranges = []
            matchCount = 0
            currentIndex = 0
            return
        }
        // Empty matches (`^`, `x*`) can't be selected or replaced meaningfully.
        let found = searcher.matches(in: text, limit: Self.maxMatches).filter { $0.length > 0 }
        ranges = found
        matchCount = found.count
        guard !found.isEmpty else { currentIndex = 0; return }
        let caret = editor.textView.selectedRange().location
        let start = selectFromCaret ? (found.firstIndex { $0.location >= caret } ?? 0) : max(currentIndex - 1, 0)
        select(min(start, found.count - 1), in: editor)
    }

    func step(_ delta: Int, in editor: EditorController?) {
        guard let editor, !ranges.isEmpty else { return }
        // Edits since the last search may have moved things; refresh before stepping.
        if highlighted !== editor { search(in: editor); return }
        let next = ((currentIndex - 1 + delta) % ranges.count + ranges.count) % ranges.count
        select(next, in: editor)
    }

    // MARK: - Replace

    /// Replaces the current match, then moves on to the next.
    func replaceCurrent(in editor: EditorController?) {
        guard let editor, currentIndex > 0, ranges.indices.contains(currentIndex - 1),
              let searcher = try? TextSearcher(query: query, options: options) else { return }
        let text = editor.textView.string as NSString
        let range = ranges[currentIndex - 1]
        guard NSMaxRange(range) <= text.length else { return }
        let replacement = searcher.replacement(for: range, in: text, template: replaceText)
        guard editor.applyEdits([(range, replacement)]) else { return }
        let caret = range.location + (replacement as NSString).length
        editor.textView.setSelectedRange(NSRange(location: caret, length: 0))
        search(in: editor)
    }

    /// Replaces every match as one undoable change. Returns how many were replaced.
    @discardableResult
    func replaceAll(in editor: EditorController?) -> Int {
        guard let editor, !query.isEmpty, let searcher = try? TextSearcher(query: query, options: options) else { return 0 }
        let text = editor.textView.string as NSString
        let edits = searcher.replacements(in: text, template: replaceText, limit: Self.maxMatches).filter { $0.range.length > 0 }
        guard !edits.isEmpty, editor.applyEdits(edits.map { (range: $0.range, text: $0.text) }) else { return 0 }
        search(in: editor)
        return edits.count
    }

    private func select(_ index: Int, in editor: EditorController) {
        currentIndex = index + 1
        paint(editor: editor, current: index)
        let range = ranges[index]
        editor.textView.setSelectedRange(range)
        editor.textView.scrollRangeToVisible(range)
        editor.textView.showFindIndicator(for: range)
    }

    private func paint(editor: EditorController, current: Int) {
        guard let layout = editor.textView.textLayoutManager else { return }
        clearHighlights()
        highlighted = editor
        for (index, range) in ranges.enumerated() {
            guard let textRange = editor.textRange(for: range) else { continue }
            let color = index == current
                ? NSColor.systemOrange.withAlphaComponent(0.55)
                : NSColor.systemYellow.withAlphaComponent(0.35)
            layout.addRenderingAttribute(.backgroundColor, value: color, for: textRange)
        }
    }

    private func clearHighlights() {
        guard let editor = highlighted, let layout = editor.textView.textLayoutManager else {
            highlighted = nil
            return
        }
        layout.removeRenderingAttribute(.backgroundColor, for: layout.documentRange)
        highlighted = nil
    }
}
