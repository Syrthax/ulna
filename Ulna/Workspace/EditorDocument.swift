import AppKit
import Observation
import UlnaCore
import UlnaLSP

/// One open file. The editor (text view) is created lazily the first time the tab is shown.
@MainActor
@Observable
final class EditorDocument: Identifiable {
    let id = UUID()
    private(set) var url: URL
    let language: LanguageID
    private(set) var isDirty = false
    var cursor = TextPosition(line: 0, character: 0)
    var selectionSpan = TextSpan(start: TextPosition(line: 0, character: 0), end: TextPosition(line: 0, character: 0))
    /// Code or rendered preview (Markdown and SVG only).
    var viewMode = DocumentViewMode.code
    private(set) var lineEnding: LineEnding
    private(set) var encoding: String.Encoding
    /// Bumped on every edit; LSP and the extension host use it as the document version.
    private(set) var version = 1
    /// The language server's outline of the file (breadcrumbs, sticky scroll). Refreshed after typing pauses.
    var symbols: [SymbolItem] = []
    /// The topmost line in view (zero-based), for sticky scroll.
    var firstVisibleLine = 0

    /// Called after the text changes (typing or reload). The workspace forwards it to language servers.
    @ObservationIgnored var onEdit: ((EditorDocument) -> Void)?
    /// Language commands from the editor itself (⌘-click, the context menu), at a position if the editor has one.
    @ObservationIgnored var onCommand: ((EditorDocument, EditorCommand, TextPosition?) -> Void)?
    /// Gives the editor access to the workspace's language servers.
    @ObservationIgnored var languageProvider: (() -> LanguageService?)?
    @ObservationIgnored private var initialText: String?
    @ObservationIgnored private var savedModificationDate: Date?
    @ObservationIgnored private var editorStorage: EditorController?
    /// Caret and scroll from a saved session, applied when the editor is first created.
    @ObservationIgnored private var pendingView: (cursor: Int, scrollY: Double)?

    var name: String { url.lastPathComponent }

    init(url: URL, file: TextFile) {
        self.url = url
        self.language = LanguageID.detect(for: url)
        self.lineEnding = file.lineEnding
        self.encoding = file.encoding
        self.initialText = file.text
        self.savedModificationDate = file.modificationDate
    }

    var editor: EditorController {
        if let editorStorage { return editorStorage }
        let controller = EditorController(text: initialText ?? "", language: language)
        initialText = nil
        controller.document = self
        controller.onTextChange = { [weak self] in self?.didEdit() }
        controller.onSelectionChange = { [weak self] position in self?.cursor = position }
        controller.onSelectionSpanChange = { [weak self] span in self?.selectionSpan = span }
        controller.onFirstVisibleLineChange = { [weak self] line in
            if self?.firstVisibleLine != line { self?.firstVisibleLine = line }
        }
        controller.completion.languageService = { [weak self] in self?.languageProvider?() }
        editorStorage = controller
        if let view = pendingView {
            pendingView = nil
            controller.restoreView(cursor: view.cursor, scrollY: view.scrollY)
        }
        return controller
    }

    /// The editor exists (the tab has been shown); markers and the like needn't create one just to update it.
    var hasEditor: Bool { editorStorage != nil }

    // MARK: - Session

    /// Caret offset (UTF-16) and vertical scroll, for saving.
    var viewState: (cursor: Int, scrollY: Double) {
        guard let editorStorage else { return pendingView ?? (0, 0) }
        return (editorStorage.textView.selectedRange().location, Double(editorStorage.scrollView.contentView.bounds.origin.y))
    }

    var savedDiskTime: Double? { savedModificationDate?.timeIntervalSince1970 }

    func restoreView(cursor: Int, scrollY: Double) {
        if let editorStorage { editorStorage.restoreView(cursor: cursor, scrollY: scrollY) } else { pendingView = (cursor, scrollY) }
    }

    /// Puts back text that was unsaved when the app last closed. The tab is dirty again; if the file also changed on
    /// disk meanwhile, the usual "changed on disk" prompt follows.
    func adoptUnsavedText(_ text: String, diskModified: Double?) {
        if let editorStorage { editorStorage.replaceAllText(text) } else { initialText = text }
        if let diskModified { savedModificationDate = Date(timeIntervalSince1970: diskModified) }
        isDirty = true
        version += 1
        onEdit?(self)
    }

    var text: String { editorStorage?.text ?? initialText ?? "" }

    private func didEdit() {
        version += 1
        if !isDirty { isDirty = true }
        onEdit?(self)
    }

    /// The file was renamed or its folder moved. Text and undo history stay as they are.
    func relocate(to newURL: URL) {
        url = newURL.standardizedFileURL
        savedModificationDate = TextFile.modificationDate(of: url)
    }

    // MARK: - Disk

    func save() throws(TextFileError) {
        try TextFile.write(text, to: url, encoding: encoding)
        savedModificationDate = TextFile.modificationDate(of: url)
        isDirty = false
    }

    enum ExternalChange { case none, reloaded, deleted }

    /// Checks whether the file changed on disk and, if so, shows the new text with what changed marked for review
    /// (the old text is kept until the change is accepted or undone). Unsaved edits are part of the "old" text, so
    /// Undo gives them back.
    func checkDisk() -> ExternalChange {
        guard FileManager.default.fileExists(atPath: url.path) else { return .deleted }
        let current = TextFile.modificationDate(of: url)
        guard let current, current != savedModificationDate else { return .none }
        return reload(review: true) ? .reloaded : .none
    }

    /// Reads the file again. With `review`, a visible editor keeps the text it had as the baseline of a diff;
    /// without (Revert File), any review in progress is dropped.
    @discardableResult
    func reload(review: Bool = false) -> Bool {
        do {
            let file = try TextFile.read(url)
            let before = editorStorage?.text
            if let editorStorage {
                editorStorage.replaceAllText(file.text)
                if review, let before, before != file.text { editorStorage.beginReview(base: before) } else if before != nil && !review { editorStorage.endReview() }
            } else {
                initialText = file.text
            }
            lineEnding = file.lineEnding
            encoding = file.encoding
            savedModificationDate = file.modificationDate
            isDirty = false
            version += 1
            onEdit?(self)
            return true
        } catch {
            Log.files.error("Reload failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Accept the disk's timestamp without reloading (user chose to keep their version).
    func acknowledgeDiskChange() {
        savedModificationDate = TextFile.modificationDate(of: url)
    }
}
