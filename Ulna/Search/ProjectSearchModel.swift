import AppKit
import Observation
import UlnaCore

/// Search across the project: the query, its options, the results grouped by file, and replace.
///
/// Searching runs off the main thread, streams results in as files finish, and is cancelled by the next keystroke.
/// Unsaved buffers are searched instead of the files on disk. Replacing edits open buffers (undoable) and writes
/// other files atomically.
@MainActor
@Observable
final class ProjectSearchModel {
    var query = ""
    var replacement = ""
    var include = ""
    var exclude = ""
    var caseSensitive = false
    var wholeWord = false
    var useRegex = false
    var showReplace = false
    var showFilters = false
    /// Bumped to pull keyboard focus into the search field.
    private(set) var focusToken = 0

    private(set) var results: [SearchFileResult] = []
    private(set) var isSearching = false
    private(set) var error: String?
    private(set) var truncated = false
    /// Files whose match list is folded away.
    var collapsed: Set<URL> = []
    /// The last message about a replace, shown under the summary.
    private(set) var status: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?

    var matchCount: Int { results.reduce(0) { $0 + $1.matches.count } }
    var options: SearchOptions { SearchOptions(caseSensitive: caseSensitive, wholeWord: wholeWord, regex: useRegex) }

    func focus(prefill: String? = nil, replace: Bool = false) {
        if let prefill, !prefill.isEmpty, !prefill.contains("\n") { query = prefill }
        if replace { showReplace = true }
        focusToken += 1
    }

    // MARK: - Searching

    /// Runs the search shortly after the last change (typing, toggles, filters).
    func scheduleSearch(in workspace: WorkspaceModel) {
        debounce?.cancel()
        debounce = Task { [weak self, weak workspace] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let workspace else { return }
            self.search(in: workspace)
        }
    }

    func search(in workspace: WorkspaceModel) {
        task?.cancel()
        status = nil
        error = nil
        truncated = false
        guard let root = workspace.rootURL, !query.isEmpty else {
            results = []
            isSearching = false
            return
        }
        let searcher: TextSearcher
        do {
            searcher = try TextSearcher(query: query, options: options)
        } catch {
            self.error = (error as? SearchError)?.errorDescription ?? "Invalid search"
            results = []
            isSearching = false
            return
        }
        results = []
        isSearching = true
        let openText = Dictionary(workspace.documents.map { ($0.url, $0.text) }, uniquingKeysWith: { first, _ in first })
        let stream = ProjectSearch.stream(
            files: workspace.fileIndex, root: root, searcher: searcher,
            include: GlobSet(include), exclude: GlobSet(exclude), openText: openText
        )
        task = Task { [weak self] in
            var batch: [SearchFileResult] = []
            var lastFlush = ContinuousClock.now
            var total = 0
            for await result in stream {
                if Task.isCancelled { return }
                batch.append(result)
                total += result.matches.count
                // Show results as they arrive, but not once per file.
                if ContinuousClock.now - lastFlush > .milliseconds(120) {
                    self?.merge(batch, root: root)
                    batch = []
                    lastFlush = ContinuousClock.now
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.merge(batch, root: root)
            self.truncated = total >= ProjectSearch.defaultMaxMatches
            self.isSearching = false
        }
    }

    private func merge(_ batch: [SearchFileResult], root: URL) {
        guard !batch.isEmpty else { return }
        results = (results + batch).sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    func clear() {
        task?.cancel()
        debounce?.cancel()
        results = []
        isSearching = false
        error = nil
        status = nil
    }

    /// Takes a match (or a whole file) out of the results, so a following Replace All leaves it alone.
    func dismiss(_ file: SearchFileResult, match: SearchMatch? = nil) {
        guard let index = results.firstIndex(where: { $0.id == file.id }) else { return }
        if let match {
            let remaining = file.matches.filter { $0.id != match.id }
            if remaining.isEmpty {
                results.remove(at: index)
            } else {
                results[index] = SearchFileResult(url: file.url, matches: remaining)
            }
        } else {
            results.remove(at: index)
        }
    }

    // MARK: - Replacing

    /// Replaces every listed match (all results, one file, or one match). Returns how many were replaced.
    @discardableResult
    func replace(_ files: [SearchFileResult], in workspace: WorkspaceModel) -> Int {
        guard let searcher = try? TextSearcher(query: query, options: options) else { return 0 }
        var replaced = 0
        var failures: [String] = []
        for file in files {
            let offsets = Set(file.matches.map(\.offset))
            if let document = workspace.documents.first(where: { $0.url == file.url }) {
                replaced += replaceInBuffer(document, searcher: searcher, offsets: offsets)
            } else {
                do {
                    replaced += try ProjectSearch.replaceOnDisk(file.url, searcher: searcher, template: replacement, offsets: offsets)
                    workspace.language?.filesChanged([file.url], type: 2)
                } catch {
                    failures.append(file.url.lastPathComponent)
                }
            }
        }
        status = failures.isEmpty
            ? "Replaced \(replaced) occurrence\(replaced == 1 ? "" : "s")"
            : "Replaced \(replaced); couldn’t write \(failures.prefix(3).joined(separator: ", "))"
        workspace.refreshTree()
        search(in: workspace)
        return replaced
    }

    /// An open file is edited in its buffer: undoable, and unsaved until the user saves.
    private func replaceInBuffer(_ document: EditorDocument, searcher: TextSearcher, offsets: Set<Int>) -> Int {
        let editor = document.editor
        let text = editor.textView.string as NSString
        let edits = searcher.replacements(in: text, template: replacement).filter { offsets.contains($0.range.location) }
        guard !edits.isEmpty, editor.applyEdits(edits.map { (range: $0.range, text: $0.text) }) else { return 0 }
        return edits.count
    }
}
