import AppKit
import UlnaCore
import UlnaLSP

/// Drives the suggestion popup for one editor: when to ask, what to show, and how to insert.
///
/// Sources: the document's language server; when it has nothing (or there is none), words from the document.
/// All edits go through `insertText(_:replacementRange:)` with clamped ranges, so each accept is one undo step.
@MainActor
final class CompletionController {
    private unowned let editor: EditorController
    private let model = CompletionModel()
    private lazy var popup = CompletionPopup(model: model)
    static let memory = CompletionMemory()

    /// Provider of the language service for this editor's document (nil when no folder is open).
    var languageService: (() -> LanguageService?)?

    private var items: [CompletionItem] = []
    private var isIncomplete = false
    /// UTF-16 offset where the word being completed starts.
    private var anchor = 0
    /// Where the typed word starts: the caret must stay within it (and after it) for the list to stay relevant.
    private var wordGuard = 0
    /// Start of the word a still-running request was made for.
    private var pendingStart = 0
    /// Placeholders of the snippet just inserted, while ⇥ walks through them.
    private var snippetSession: SnippetSession?
    private var requestTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var generation = 0
    private var observers: [NSObjectProtocol] = []

    var isVisible: Bool { popup.isShowing }

    init(editor: EditorController) {
        self.editor = editor
        model.onAccept = { [weak self] index in
            self?.model.selectedIndex = index
            self?.accept()
        }
    }

    // MARK: - Triggers (called by the editor)

    /// The user typed `text` (already inserted).
    func didType(_ text: String) {
        guard text.count == 1, let character = text.first else {
            hide()
            return
        }
        if Self.isWordCharacter(character) {
            // "Suggestions while typing" off: only ⌃Space (or a trigger character with a list open) shows them.
            guard Preferences.suggestOnType || isVisible else { return }
            let caret = editor.textView.selectedRange().location
            let text = editor.textView.string as NSString
            // Stay quiet where suggestions are noise: inside strings/comments, and while typing numbers.
            if !isVisible {
                let word = prefix(from: wordStart(before: caret))
                let quiet = editor.highlighter?.isInCommentOrString(at: caret)
                    ?? LexicalContext.isInStringOrComment(text, at: caret, language: editor.textView.language)
                if word.first?.isNumber == true || quiet {
                    return
                }
            }
            if isVisible && !isIncomplete {
                refilter()
            } else {
                request(trigger: nil, delay: .milliseconds(30))
            }
        } else {
            hide()
            // Only characters the server itself declares open suggestions (`.`, `::`, `->`, quotes in imports…).
            // Guessing here made `:`/`"`/`<` pop a list open, and ⏎ then accepted it instead of breaking the line.
            if languageService?() != nil, serverTriggerCharacters?.contains(text) ?? true {
                request(trigger: text, delay: .zero)
            }
        }
    }

    /// Text changed by something other than typing (delete, undo, paste).
    func textDidChange() {
        guard isVisible || requestTask != nil else { return }
        let caret = editor.textView.selectedRange().location
        if caret < anchor || caret == anchor && currentPrefix().isEmpty && items.isEmpty {
            hide()
        } else if isVisible {
            refilter()
        }
    }

    /// Caret moved. Hide once it leaves the word being completed.
    func selectionDidChange() {
        if let session = snippetSession, !session.contains(editor.textView.selectedRange()) { snippetSession = nil }
        if !isVisible, requestTask != nil, !caretStillInWord(from: pendingStart) {
            hide() // the caret moved on while the server was thinking
            return
        }
        guard isVisible else { return }
        if !caretStillInWord(from: wordGuard) { hide() }
    }

    /// True while the caret sits in (or right after) the word that starts at `start`, with nothing selected.
    private func caretStillInWord(from start: Int) -> Bool {
        let selection = editor.textView.selectedRange()
        guard selection.length == 0, selection.location >= start else { return false }
        let between = (editor.textView.string as NSString).ulnaSubstring(
            with: NSRange(location: start, length: selection.location - start)
        )
        return !between.contains { !Self.isWordCharacter($0) }
    }

    /// Explicit invocation (⌃Space / ⌥Esc).
    func trigger() {
        request(trigger: nil, delay: .zero, explicit: true)
    }

    /// Keyboard commands while visible. Returns true when handled.
    func handle(_ selector: Selector) -> Bool {
        guard isVisible else {
            if selector == #selector(NSResponder.cancelOperation(_:)), snippetSession != nil {
                snippetSession = nil
                return true
            }
            return false
        }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): model.move(by: -1)
        case #selector(NSResponder.moveDown(_:)): model.move(by: 1)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)):
            model.moveClamped(by: -CompletionListView.visibleRows)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)):
            model.moveClamped(by: CompletionListView.visibleRows)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            accept()
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.moveLeft(_:)),
             #selector(NSResponder.moveRight(_:)):
            return false // let the text view act; text/selection change handlers update us
        default:
            hide()
            return false
        }
        if model.selectedIndex >= 0 { selectionChangedInList() }
        return true
    }

    /// If `text` is a commit character of the selected item, accepts it first. Returns true if accepted.
    func commitIfNeeded(before text: String) -> Bool {
        guard isVisible, text.count == 1, let item = model.selected?.item,
              item.commitCharacters.contains(text) else { return false }
        // Don't let `foo(` silently turn `foo` into some other fuzzy match: commit only what the typed text begins.
        let typed = currentPrefix()
        if !typed.isEmpty, !item.filterText.lowercased().hasPrefix(typed.lowercased()) { return false }
        accept()
        return true
    }

    func hide() {
        requestTask?.cancel()
        requestTask = nil
        resolveTask?.cancel()
        generation += 1
        if popup.isShowing { popup.dismiss() }
        stopObserving()
    }

    // MARK: - Requesting

    /// The server's declared trigger characters; nil until a server has been asked.
    private var serverTriggerCharacters: Set<String>?

    private func request(trigger: String?, delay: Duration, explicit: Bool = false) {
        requestTask?.cancel()
        generation += 1
        let current = generation
        let caret = editor.textView.selectedRange().location
        let start = trigger == nil ? wordStart(before: caret) : caret
        pendingStart = start
        let document = editor.document
        let service = languageService?()

        requestTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }

            var result: (items: [CompletionItem], isIncomplete: Bool) = ([], false)
            if let document, let service, let server = await service.server(for: document) {
                await service.flush(document)
                let declared = await server.completionTriggerCharacters
                self.serverTriggerCharacters = declared
                guard !Task.isCancelled, current == self.generation else { return }
                if let trigger, !declared.contains(trigger) {
                    self.requestTask = nil
                    return
                }
                let position = self.editor.lineIndex.position(at: self.editor.textView.selectedRange().location)
                result = await server.completion(document.url, at: position, triggerCharacter: trigger)
            }
            guard !Task.isCancelled, current == self.generation else { return }
            // Extensions' providers answer for ordinary typing and ⌃Space (their own trigger characters aren't known).
            if trigger == nil, let extensionCompletions = self.editor.extensionCompletions {
                let position = self.editor.lineIndex.position(at: self.editor.textView.selectedRange().location)
                let extra = await extensionCompletions(position)
                guard !Task.isCancelled, current == self.generation else { return }
                let known = Set(result.items.map(\.label))
                result.items += extra.filter { !known.contains($0.label) }
            }

            // The caret may have left the word (⏎, arrows, a click) while the server was answering.
            guard self.caretStillInWord(from: start) else {
                self.requestTask = nil
                return
            }

            if result.items.isEmpty && trigger == nil {
                let prefix = self.prefix(from: start)
                guard explicit || !prefix.isEmpty else { return }
                result.items = CompletionRanking.documentWords(
                    in: self.editor.text, excluding: self.fullWord(from: start),
                    keywords: SyntaxGrammar.for(self.editor.textView.language).completionKeywords,
                    snippets: FallbackSnippets.templates(for: self.editor.textView.language),
                    builtins: FallbackBuiltins.names(for: self.editor.textView.language),
                    valueKeywordsOnly: self.expectsValue(before: start)
                        ? FallbackBuiltins.nonValueKeywords(for: self.editor.textView.language) : []
                )
            }
            self.items = result.items
            self.isIncomplete = result.isIncomplete
            self.wordGuard = start
            self.anchor = self.replaceStart(of: result.items, wordStart: start)
            self.model.resolved = [:]
            self.requestTask = nil
            self.refilter()
        }
    }

    private func refilter() {
        let prefix = currentPrefix()
        let ranked = CompletionRanking.rank(items, prefix: prefix, memory: Self.memory)
        // Nothing to offer, or the only option is exactly what's typed: stay out of the way.
        if ranked.isEmpty || (ranked.count == 1 && ranked[0].item.insertText == prefix) {
            hide()
            return
        }
        model.items = ranked
        model.revision += 1
        model.selectedIndex = 0
        show()
        selectionChangedInList()
    }

    // MARK: - Showing

    private func show() {
        guard let window = editor.textView.window, window.isKeyWindow else { return }
        placePopup()
        startObserving(window)
    }

    private func selectionChangedInList() {
        guard isVisible else { return }
        placePopup()
        resolveSelected()
    }

    /// Positions the popup at the start of the word, in the editor container's coordinates.
    private func placePopup() {
        guard let container = editor.scrollView.superview, let window = editor.textView.window else { return }
        var actual = NSRange()
        let screenRect = editor.textView.firstRect(forCharacterRange: NSRange(location: anchor, length: 0), actualRange: &actual)
        guard screenRect != .zero else { return }
        let rect = container.convert(window.convertFromScreen(screenRect), from: nil)
        popup.show(in: container, below: rect, bottomReserve: editor.scrollView.contentInsets.bottom)
    }

    /// Fetches documentation for the selected item (debounced), then resizes the panel.
    private func resolveSelected() {
        resolveTask?.cancel()
        guard let item = model.selected?.item, model.resolved[item.id] == nil,
              let document = editor.document, let service = languageService?() else { return }
        let requestGeneration = generation
        resolveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let server = await service.server(for: document) else { return }
            let resolved = await server.resolve(item)
            guard !Task.isCancelled, let self, self.isVisible, self.generation == requestGeneration,
                  self.model.selected?.item.label == item.label else { return }
            self.model.resolved[item.id] = resolved
            self.placePopup()
        }
    }

    private func startObserving(_ window: NSWindow) {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let hideHandler: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
        observers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: hideHandler),
            center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main, using: hideHandler),
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main, using: hideHandler),
            center.addObserver(forName: NSView.boundsDidChangeNotification, object: editor.scrollView.contentView,
                               queue: .main, using: hideHandler),
        ]
    }

    private func stopObserving() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    // MARK: - Accepting

    func accept() {
        guard let ranked = model.selected else { return hide() }
        let item = model.resolved[ranked.item.id] ?? ranked.item
        let prefix = currentPrefix()
        Self.memory.record(label: item.label, prefix: prefix)
        let unresolved = model.resolved[ranked.item.id] == nil
        hide()
        let mainStart = apply(item)

        // Servers often attach auto-imports only on resolve. Apply them afterwards if the text hasn't moved on.
        guard unresolved, let mainStart, let document = editor.document, let service = languageService?() else { return }
        let version = document.version
        Task { [weak self] in
            guard let server = await service.server(for: document) else { return }
            let resolved = await server.resolve(item)
            guard let self, document.version == version, !resolved.additionalTextEdits.isEmpty else { return }
            self.applyAdditionalEdits(resolved.additionalTextEdits, before: mainStart)
        }
    }

    /// Inserts an item. Returns the start offset of the main edit.
    @discardableResult
    private func apply(_ item: CompletionItem) -> Int? {
        let textView = editor.textView
        let index = editor.lineIndex
        let caret = textView.selectedRange().location

        var range: NSRange
        if let edit = item.textEdit {
            let start = index.offset(of: edit.range.start)
            let end = max(index.offset(of: edit.range.end), caret) // include characters typed since the request
            range = index.clamp(NSRange(location: min(start, caret), length: end - min(start, caret)))
        } else {
            range = index.clamp(NSRange(location: anchor, length: caret - anchor))
        }

        // Multi-line items arrive indented for column 0: fit them to the line they land on.
        let source = Snippet.adjustIndentation(
            item.insertText, lineIndent: lineIndent(at: range.location),
            unit: textView.insertSpaces ? String(repeating: " ", count: max(textView.tabWidth, 1)) : "\t"
        )
        let snippet = item.isSnippet ? Snippet.parse(source) : nil
        let text = snippet?.text ?? source
        snippetSession = nil
        textView.applyingCompletion = true
        textView.insertText(text, replacementRange: range)
        textView.applyingCompletion = false

        if let snippet, !snippet.tabStops.isEmpty {
            let selection = snippet.initialSelection
            let target = NSRange(location: range.location + selection.location, length: selection.length)
            textView.setSelectedRange(editor.lineIndex.clamp(target))
            // Registered before the additional edits so those shift the placeholders like any other edit.
            snippetSession = SnippetSession(snippet: snippet, origin: range.location)
        }
        applyAdditionalEdits(item.additionalTextEdits, before: range.location)
        return range.location
    }

    /// Applies edits that lie entirely before `limit` (e.g. imports at the top), bottom-up, keeping the caret in place.
    private func applyAdditionalEdits(_ edits: [TextEdit], before limit: Int) {
        guard !edits.isEmpty else { return }
        let textView = editor.textView
        let index = editor.lineIndex
        let ranges = edits.map { (index.nsRange(of: $0.range), $0.newText) }
            .filter { NSMaxRange($0.0) <= limit }
            .sorted { $0.0.location > $1.0.location }
        guard !ranges.isEmpty else { return }
        var selection = textView.selectedRange()
        textView.undoManager?.beginUndoGrouping()
        for (range, newText) in ranges {
            let safe = (textView.string as NSString).ulnaClamp(range)
            guard textView.shouldChangeText(in: safe, replacementString: newText) else { continue }
            textView.textStorage?.replaceCharacters(in: safe, with: newText)
            textView.didChangeText()
            selection.location += (newText as NSString).length - safe.length
        }
        textView.undoManager?.endUndoGrouping()
        textView.setSelectedRange((textView.string as NSString).ulnaClamp(selection))
    }

    // MARK: - Snippet placeholders

    /// Every edit, before it happens: keeps the placeholders of an active snippet in step.
    func willReplace(_ range: NSRange, with text: String) {
        guard snippetSession != nil else { return }
        snippetSession?.willReplace(range, newLength: (text as NSString).length)
        if snippetSession?.isFinished == true { snippetSession = nil }
    }

    /// ⇥ / ⇧⇥ inside an inserted snippet. Returns true when it moved to a placeholder.
    func advanceSnippet(forward: Bool) -> Bool {
        guard var session = snippetSession, let range = session.advance(forward: forward) else { return false }
        snippetSession = session.isFinished ? nil : session
        editor.textView.setSelectedRange((editor.textView.string as NSString).ulnaClamp(range))
        return true
    }

    // MARK: - Text helpers

    /// Where replacement starts: the server's edit range, when it begins just before the typed word
    /// (`$name`, `@Override`), so the fuzzy prefix is the text the server meant to match.
    private func replaceStart(of items: [CompletionItem], wordStart: Int) -> Int {
        guard let edit = items.lazy.compactMap(\.textEdit).first else { return wordStart }
        let offset = editor.lineIndex.offset(of: edit.range.start)
        guard offset < wordStart, wordStart - offset <= 3 else { return wordStart }
        let lead = (editor.textView.string as NSString).ulnaSubstring(
            with: NSRange(location: offset, length: wordStart - offset)
        )
        return lead.contains(where: { $0.isWhitespace || $0.isNewline }) ? wordStart : offset
    }

    private func lineIndent(at location: Int) -> String {
        let text = editor.textView.string as NSString
        let line = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        let content = text.ulnaSubstring(with: line)
        return String(content.prefix { $0 == " " || $0 == "\t" })
    }

    /// The whole word around the caret (typed part plus what follows), so it is never suggested to itself.
    private func fullWord(from start: Int) -> String {
        let ns = editor.textView.string as NSString
        var end = editor.textView.selectedRange().location
        while end < ns.length {
            let range = ns.rangeOfComposedCharacterSequence(at: end)
            guard let character = ns.substring(with: range).first, Self.isWordCharacter(character) else { break }
            end = NSMaxRange(range)
        }
        return ns.ulnaSubstring(with: NSRange(location: start, length: max(0, end - start)))
    }

    static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "$"
    }

    private func wordStart(before caret: Int) -> Int {
        let ns = editor.textView.string as NSString
        var location = max(0, min(caret, ns.length))
        while location > 0 {
            let range = ns.rangeOfComposedCharacterSequence(at: location - 1)
            let piece = ns.substring(with: range)
            guard let character = piece.first, Self.isWordCharacter(character) else { break }
            location = range.location
        }
        return location
    }

    /// True when the word starts right after `=`, `(`, `,` and the like, where only a value can go.
    private func expectsValue(before start: Int) -> Bool {
        let ns = editor.textView.string as NSString
        var location = start
        while location > 0, [" ", "\t"].contains(ns.substring(with: NSRange(location: location - 1, length: 1))) { location -= 1 }
        guard location > 0 else { return false }
        return "=(,[{+-*/%<>!&|".contains(ns.substring(with: NSRange(location: location - 1, length: 1)))
    }

    private func prefix(from start: Int) -> String {
        let caret = editor.textView.selectedRange().location
        guard caret >= start else { return "" }
        return (editor.textView.string as NSString).ulnaSubstring(with: NSRange(location: start, length: caret - start))
    }

    private func currentPrefix() -> String { prefix(from: anchor) }
}
