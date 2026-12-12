import AppKit
import Observation

/// In-file search: the query, the matches in the active editor, and which one is current.
@MainActor
@Observable
final class FindState {
    static let maxMatches = 5_000

    var isVisible = false
    var query = ""
    var caseSensitive = false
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

    func hide() {
        isVisible = false
        clearHighlights()
        ranges = []
        matchCount = 0
        currentIndex = 0
    }

    /// Re-runs the search in `editor`, selecting the first match at or after the caret.
    func search(in editor: EditorController?, selectFromCaret: Bool = true) {
        clearHighlights()
        guard let editor, isVisible, !query.isEmpty else {
            ranges = []
            matchCount = 0
            currentIndex = 0
            return
        }
        let text = editor.textView.string as NSString
        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var found: [NSRange] = []
        var location = 0
        while location < text.length, found.count < Self.maxMatches {
            let range = text.range(of: query, options: options, range: NSRange(location: location, length: text.length - location))
            if range.location == NSNotFound { break }
            found.append(range)
            location = range.location + max(range.length, 1)
        }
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
