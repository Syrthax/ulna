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
    /// Every editor still wearing our highlights (a tab switch leaves the old one painted until the next search).
    @ObservationIgnored private var painted: [WeakEditor] = []

    @ObservationIgnored private var editObserver: NSObjectProtocol?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    private struct WeakEditor { weak var editor: EditorController? }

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
        if !painted.contains(where: { $0.editor === editor }) { search(in: editor); return }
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
    }

    private func paint(editor: EditorController, current: Int) {
        if !painted.contains(where: { $0.editor === editor }) { clearHighlights() }
        painted = [WeakEditor(editor: editor)]
        editor.overlay.findMatches = (ranges, current)
        observeEdits(in: editor)
    }

    /// Matches move when the text is edited; re-find (without touching the selection) shortly after typing stops.
    private func observeEdits(in editor: EditorController) {
        if let token = editObserver { NotificationCenter.default.removeObserver(token) }
        editObserver = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification, object: editor.textView, queue: .main
        ) { [weak self, weak editor] _ in
            MainActor.assumeIsolated {
                guard let self, let editor else { return }
                self.refreshTask?.cancel()
                self.refreshTask = Task { @MainActor [weak self, weak editor] in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled, let self, let editor else { return }
                    self.refresh(in: editor)
                }
            }
        }
    }

    /// Re-runs the search after an edit: new match list and count, caret-relative current match, no selection change.
    private func refresh(in editor: EditorController) {
        guard isVisible, !query.isEmpty, let searcher = try? TextSearcher(query: query, options: options) else { return }
        let text = editor.textView.string as NSString
        ranges = searcher.matches(in: text, limit: Self.maxMatches).filter { $0.length > 0 }
        matchCount = ranges.count
        let caret = editor.textView.selectedRange().location
        let next = ranges.firstIndex { $0.location >= caret } ?? max(ranges.count - 1, 0)
        currentIndex = ranges.isEmpty ? 0 : next + 1
        editor.overlay.findMatches = (ranges, ranges.isEmpty ? nil : next)
    }

    private func clearHighlights() {
        refreshTask?.cancel()
        if let token = editObserver { NotificationCenter.default.removeObserver(token) }
        editObserver = nil
        for entry in painted { entry.editor?.overlay.findMatches = ([], nil) }
        painted = []
    }
}
