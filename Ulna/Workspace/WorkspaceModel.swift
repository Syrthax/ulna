import AppKit
import Observation
import UlnaCore
import UlnaLSP

/// State of one window: the open folder, its tabs, and transient UI such as the palette and alerts.
@MainActor
@Observable
final class WorkspaceModel {
    private(set) var rootURL: URL?
    private(set) var documents: [EditorDocument] = []
    var activeDocumentID: EditorDocument.ID? { didSet { splitActiveChanged(from: oldValue) } }
    /// While the editor is split: the file in the pane that isn't active.
    var splitOtherID: EditorDocument.ID?
    /// Whether the active file is in the right pane.
    var splitActiveOnRight = true
    var palette: PaletteMode?
    var notice: Notice?
    var pendingClose: EditorDocument?
    private(set) var fileIndex: [URL] = []
    private(set) var language: LanguageService?
    private(set) var isIndexing = false
    /// Bumped to ask the sidebar to reload its tree.
    private(set) var treeGeneration = 0
    /// The explorer's selected row (file or folder). New files go next to it.
    var treeSelection: URL?
    /// An inline name field open in the explorer (new file, new folder or rename).
    var treeEdit: TreeEdit?
    /// A file shown in Quick Look (Space in the explorer).
    var quickLookURL: URL?
    /// Waiting for "Move to Trash?" confirmation.
    var pendingTrash: URL?
    let terminals = TerminalPanelModel()
    let runner = RunModel()
    let toasts = ToastCenter()
    let git = GitModel()
    let search = ProjectSearchModel()
    let extensionHost = ExtensionHostModel()
    /// Step-through debugging and breakpoints.
    let debug = DebugModel()
    let testing = TestingModel()
    /// A marketplace extension's page, shown in place of the editor while set.
    var extensionDetail: MarketplaceExtension?
    /// What the sidebar shows: the file explorer or source control.
    var sidebarMode = SidebarMode.files
    var containerID: String?
    var showRepositories = false
    /// In-file search state for the active editor.
    var find = FindState()
    /// Sidebar filter: when not empty the explorer shows matching files instead of the tree.
    var fileFilter = ""
    /// Bumped to pull keyboard focus into the sidebar search field.
    private(set) var fileSearchFocusToken = 0
    /// A list the palette is showing for the user to choose from (references, code actions…).
    var picker: PalettePicker?
    /// A rename waiting for its new name.
    var renameRequest: RenameRequest?
    /// Where Back and Forward go.
    var navigationBack: [NavigationPoint] = []
    var navigationForward: [NavigationPoint] = []

    /// A file's diff shown in place of the editor, from the Source Control list.
    var gitDiff: GitDiffRequest?
    /// The Problems panel under the editor.
    var showProblems = false
    /// Open files' committed text for gutter markers. `.some(nil)` means "not comparable" (ignored file).
    @ObservationIgnored var gutterBase: [URL: String?] = [:]
    @ObservationIgnored var gutterTasks: [EditorDocument.ID: Task<Void, Never>] = [:]
    @ObservationIgnored var sessionTask: Task<Void, Never>?
    /// While a saved session is being reopened, so the half-restored state isn't saved over it.
    @ObservationIgnored var isRestoringSession = false
    /// "Don’t Save" on quit: unsaved text must not come back from the session either.
    @ObservationIgnored var discardUnsavedInSession = false

    @ObservationIgnored var blameTask: Task<Void, Never>?
    @ObservationIgnored var inlayTask: Task<Void, Never>?
    @ObservationIgnored var symbolsTask: Task<Void, Never>?
    @ObservationIgnored var codeLensTask: Task<Void, Never>?
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: FileSystemWatcher?
    @ObservationIgnored private var indexDebounce: Task<Void, Never>?

    init() {
        WorkspaceRegistry.shared.register(self)
        git.onError = { [weak self] message in self?.notice = Notice(title: "Git", message: message) }
        extensionHost.openFile = { [weak self] url in self?.open(url) }
        extensionHost.terminals = terminals
        extensionHost.reveal = { [weak self] url, line, character in self?.reveal(url, at: TextPosition(line: line, character: character)) }
        extensionHost.applyEdits = { [weak self] url, edits in
            guard let self else { return false }
            let url = url.standardizedFileURL
            if !self.documents.contains(where: { $0.url == url }) { self.open(url) }
            guard let document = self.documents.first(where: { $0.url == url }) else { return false }
            let index = document.editor.lineIndex
            return document.editor.applyEdits(edits.map { (index.nsRange(of: $0.range), $0.text) })
        }
        extensionHost.showToast = { [weak self] toast in self?.toasts.show(toast) }
        configureDebugger()
    }

    /// Flips a Markdown / SVG file between its source and its rendering.
    func togglePreview() {
        guard let document = activeDocument, document.isPreviewable else { return }
        document.viewMode = document.viewMode == .code ? .preview : .code
        if document.viewMode == .code { find.hide() }
    }

    func showFind(replace: Bool = false) {
        guard let document = activeDocument else { return }
        document.viewMode = .code
        let textView = document.editor.textView
        let selected = (textView.string as NSString).substring(with: textView.selectedRange())
        if replace { find.isReplaceVisible = true }
        find.show(prefill: selected)
        find.search(in: document.editor)
    }

    /// ⇧⌘F / ⇧⌘H: opens the Search sidebar, prefilled with the selection.
    func showSearch(replace: Bool = false) {
        guard rootURL != nil else { return }
        var selected: String?
        if let textView = activeDocument?.editor.textView, textView.selectedRange().length > 0 {
            selected = (textView.string as NSString).substring(with: textView.selectedRange())
        }
        sidebarMode = .search
        search.focus(prefill: selected, replace: replace)
        if selected != nil { search.search(in: self) }
    }

    /// Opens a search result with its match selected.
    func reveal(_ match: SearchMatch, in url: URL) {
        open(url)
        guard let document = activeDocument, document.url == url.standardizedFileURL else { return }
        let editor = document.editor
        let range = editor.lineIndex.clamp(NSRange(location: match.offset, length: match.length))
        editor.textView.setSelectedRange(range)
        editor.textView.scrollRangeToVisible(range)
        editor.focus()
    }

    func focusFileSearch() { fileSearchFocusToken += 1 }

    var activeDocument: EditorDocument? {
        documents.first { $0.id == activeDocumentID }
    }

    var hasUnsavedChanges: Bool { documents.contains { $0.isDirty } }

    var title: String { rootURL?.lastPathComponent ?? "Ulna" }

    // MARK: - Folder

    func openFolder(_ url: URL) {
        guard url != rootURL else { return }
        saveSessionNow()
        rootURL = url
        language?.shutdown()
        search.clear()
        language = LanguageService(root: url)
        language?.onDiagnostics = { [weak self] url, items in self?.extensionHost.languageServerDiagnostics(url, items) }
        language?.applyEdit = { [weak self] edit in self?.apply(edit) ?? false }
        for document in documents { language?.didOpen(document) }
        treeGeneration += 1
        treeSelection = nil
        treeEdit = nil
        RecentFolders.add(url)
        RecentItems.shared.add(folder: url)
        gutterBase = [:]
        rebuildIndex()
        git.setFolder(url)
        extensionHost.start(root: url)
        for document in documents { extensionHost.didOpen(document) }
        watcher = FileSystemWatcher(root: url) { [weak self] in self?.filesChangedOnDisk() }
        restoreSession()
    }

    /// Something under the root changed (terminal, git, another app). Refresh the tree now and the index soon.
    private func filesChangedOnDisk() {
        treeGeneration += 1
        checkExternalChanges()
        Task { await git.refresh() }
        indexDebounce?.cancel()
        indexDebounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.rebuildIndex()
        }
    }

    /// Stops background work tied to this window (language servers, shells, file watching).
    func shutdown() {
        saveSessionNow()
        language?.shutdown()
        extensionHost.shutdown()
        runner.stop()
        debug.stop()
        terminals.shutdown()
        watcher = nil
        indexTask?.cancel()
        indexDebounce?.cancel()
    }

    func refreshTree() {
        treeGeneration += 1
        rebuildIndex()
    }

    private func rebuildIndex() {
        indexTask?.cancel()
        guard let root = rootURL else { fileIndex = []; return }
        isIndexing = true
        indexTask = Task { [weak self] in
            let files = await Task.detached(priority: .utility) { FileScanner.allFiles(under: root) }.value
            guard !Task.isCancelled, let self, self.rootURL == root else { return }
            self.fileIndex = files
            self.isIndexing = false
        }
    }

    func relativePath(_ url: URL) -> String {
        guard let root = rootURL?.standardizedFileURL.path else { return url.path }
        let path = url.standardizedFileURL.path
        if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        return path
    }

    // MARK: - Documents

    func open(_ url: URL, remember: Bool = true) {
        extensionDetail = nil
        extensionHost.activePanelID = nil
        gitDiff = nil
        let url = url.standardizedFileURL
        if remember { RecentItems.shared.add(file: url) }
        if let existing = documents.first(where: { $0.url == url }) {
            activeDocumentID = existing.id
            return
        }
        do {
            let file = try TextFile.read(url)
            let document = EditorDocument(url: url, file: file)
            document.onEdit = { [weak self] document in
                self?.language?.didChange(document)
                self?.extensionHost.didChange(document)
                self?.updateGutter(for: document, fetchBase: false)
                self?.scheduleSessionSave()
            }
            document.languageProvider = { [weak self] in self?.language }
            document.onCommand = { [weak self] document, command, position in
                self?.perform(command, in: document, at: position)
            }
            language?.didOpen(document)
            extensionHost.didOpen(document)
            attachDebugger(to: document)
            if let activeIndex = documents.firstIndex(where: { $0.id == activeDocumentID }) {
                documents.insert(document, at: activeIndex + 1)
            } else {
                documents.append(document)
            }
            activeDocumentID = document.id
        } catch {
            notice = Notice(title: "Can’t Open File", message: error.localizedDescription)
            // Don't leave the sidebar highlighting a file that has no tab.
            if treeSelection?.standardizedFileURL == url { treeSelection = activeDocument?.url }
        }
    }

    /// Shows an extension's sidebar container.
    func openContainer(_ container: HostViewContainer) {
        containerID = container.id
        sidebarMode = .container
    }

    func activate(_ document: EditorDocument) {
        gitDiff = nil
        activeDocumentID = document.id
        scheduleSessionSave()
    }

    /// Closes a tab, asking first if it has unsaved changes.
    func requestClose(_ document: EditorDocument) {
        if document.isDirty {
            pendingClose = document
        } else {
            close(document)
        }
    }

    func close(_ document: EditorDocument) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        // Closing either side of a split leaves one pane: the file that remains.
        if let other = splitOtherID, document.id == other || document.id == activeDocumentID {
            splitOtherID = nil
            if document.id == activeDocumentID, documents.contains(where: { $0.id == other }) {
                activeDocumentID = other
            }
        }
        documents.remove(at: index)
        gutterTasks[document.id]?.cancel()
        gutterTasks[document.id] = nil
        language?.didClose(document)
        extensionHost.didClose(document)
        if activeDocumentID == document.id {
            let next = documents.indices.contains(index) ? documents[index] : documents.last
            activeDocumentID = next?.id
        }
        if pendingClose?.id == document.id { pendingClose = nil }
        scheduleSessionSave()
    }

    func closeOthers(than document: EditorDocument) {
        for other in documents where other.id != document.id && !other.isDirty { close(other) }
    }

    func selectAdjacentTab(_ step: Int) {
        guard !documents.isEmpty else { return }
        let current = documents.firstIndex { $0.id == activeDocumentID } ?? 0
        let next = (current + step + documents.count) % documents.count
        activeDocumentID = documents[next].id
    }

    @discardableResult
    func save(_ document: EditorDocument) -> Bool {
        // What was on disk before this save, for local history (small files only; read before it is replaced).
        let size = (try? document.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let previous = size <= LocalHistory.maxFileSize ? try? String(contentsOf: document.url, encoding: .utf8) : nil
        do {
            try document.save()
            recordHistory(previous: previous, saved: document.text, for: document.url)
            language?.didSave(document)
            language?.filesChanged([document.url], type: 2)
            extensionHost.didSave(document)
            debug.fileSaved(document.url)
            return true
        } catch {
            notice = Notice(title: "Can’t Save", message: error.localizedDescription)
            return false
        }
    }

    func saveActive() {
        guard let document = activeDocument else { return }
        guard Preferences.formatOnSave, document.language != .plaintext else {
            save(document)
            return
        }
        // Format first (language server, else a formatter extension); a broken formatter must never block saving.
        Task {
            _ = await formatDocument(document)
            save(document)
        }
    }

    @discardableResult
    func saveAll() -> Bool {
        // Attempt every file even if one fails.
        let results = documents.filter(\.isDirty).map { save($0) }
        return !results.contains(false)
    }

    /// Reloads files changed on disk. Called when the app becomes active.
    func checkExternalChanges() {
        for document in documents { _ = document.checkDisk() }
    }

    func goToLine(_ line: Int) {
        activeDocument?.editor.goTo(line: line)
    }

    /// Every known problem, language servers and extensions together.
    var allDiagnostics: [URL: [Diagnostic]] {
        var merged = language?.diagnostics ?? [:]
        for (url, items) in extensionHost.allDiagnostics { merged[url, default: []] += items }
        return merged
    }

    func diagnostics(for document: EditorDocument) -> [Diagnostic] {
        (language?.diagnostics[document.url] ?? []) + extensionHost.diagnostics(for: document.url)
    }

    /// Opens a location from a server (definition, problem) and reveals it.
    func reveal(_ url: URL, at position: TextPosition) {
        open(url)
        guard let document = activeDocument, document.url == url.standardizedFileURL else { return }
        document.editor.goTo(line: position.line + 1, column: position.character + 1)
    }
}

enum PaletteMode: Equatable {
    case files
    case commands
    case goToLine
    /// Symbols of the active file (`@`).
    case symbols
    /// Symbols across the workspace (`#`).
    case workspaceSymbols
    /// A prepared list: references, code actions, several definitions.
    case picker
    /// The new name for a rename.
    case rename
}

struct Notice: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

/// Weak list of open workspaces, used for the quit guard and app-wide events.
@MainActor
final class WorkspaceRegistry {
    static let shared = WorkspaceRegistry()
    private var entries: [WeakWorkspace] = []

    private struct WeakWorkspace { weak var value: WorkspaceModel? }

    func register(_ workspace: WorkspaceModel) {
        entries.removeAll { $0.value == nil }
        entries.append(WeakWorkspace(value: workspace))
    }

    var all: [WorkspaceModel] { entries.compactMap(\.value) }
}

/// Recently opened folders, most recent first.
enum RecentFolders {
    private static let key = "recentFolders"
    private static let limit = 10

    static var all: [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func add(_ url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(limit)), forKey: key)
    }
}
