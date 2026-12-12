import AppKit
import UlnaCore
import UlnaLSP

/// Owns one document's scroll view, text view, gutter and undo stack.
/// One controller per open document, so switching tabs never mixes undo history or selection.
@MainActor
final class EditorController: NSObject, NSTextViewDelegate {
    let scrollView: NSScrollView
    let textView: UlnaTextView
    let ruler: LineNumberRulerView
    let undo = UndoManager()
    private(set) var theme: EditorTheme
    weak var document: EditorDocument?

    /// Called after every user edit (the text has already changed).
    var onTextChange: (() -> Void)?
    var onSelectionChange: ((TextPosition) -> Void)?

    private(set) lazy var completion = CompletionController(editor: self)
    /// Hover information and signature help.
    private(set) lazy var intelligence = EditorIntelligence(editor: self)
    private(set) var highlighter: SyntaxHighlighter?
    private var cachedIndex: LineIndex?
    /// Whether the change being reported was announced through `shouldChangeTextIn`.
    private var editsAnnounced = false
    /// Edits announced by `shouldChangeTextIn` and not yet applied to `cachedIndex`.
    private var pendingEdits: [(range: NSRange, text: [UInt16])] = []
    let overlay = DiagnosticOverlayView(frame: .zero)
    private var scrollObserver: NSObjectProtocol?
    private var preferencesObserver: NSObjectProtocol?

    /// Line index of the current text, rebuilt lazily after edits.
    var lineIndex: LineIndex {
        // Edits can be observed mid-change (scroll and selection notifications fire before textDidChange):
        // catch up first, so every reader sees an index that matches the text it is reading.
        if !pendingEdits.isEmpty { applyPendingEdits() }
        if let cachedIndex { return cachedIndex }
        let index = LineIndex(textView.string as NSString)
        cachedIndex = index
        return index
    }

    init(text: String, language: LanguageID = .plaintext, theme: EditorTheme = .current()) {
        self.theme = theme
        let scrollView = NSScrollView()
        let textView = UlnaTextView(usingTextLayoutManager: true)
        self.scrollView = scrollView
        self.textView = textView
        self.ruler = LineNumberRulerView(scrollView: scrollView, textView: textView, theme: theme)
        super.init()
        textView.language = language
        configure()
        textView.string = text
        ruler.controller = self
        ruler.updateThickness(lineCount: lineIndex.lineCount)
        textView.completion = completion
        textView.intelligence = intelligence
        textView.onCommand = { [weak self] command, offset in
            guard let self, let document = self.document else { return }
            document.onCommand?(document, command, offset.map { self.lineIndex.position(at: $0) })
        }
        overlay.controller = self
        overlay.frame = textView.bounds
        overlay.autoresizingMask = [.width, .height]
        textView.addSubview(overlay)
        let highlighter = SyntaxHighlighter(language: language, controller: self)
        self.highlighter = highlighter.isEnabled ? highlighter : nil
        self.highlighter?.highlightVisible()
        // Open at the top, like every editor, and report that position.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
    }

    private func configure() {
        textView.tabWidth = Preferences.tabSize
        textView.insertSpaces = Preferences.insertSpaces
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.allowsCharacterPickerTouchBarItem = false

        textView.font = theme.font
        textView.textColor = theme.foreground
        textView.backgroundColor = theme.background
        textView.insertionPointColor = theme.cursor
        textView.selectedTextAttributes = [.backgroundColor: theme.selection]
        textView.typingAttributes = [.font: theme.font, .foregroundColor: theme.foreground]
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.setAccessibilityLabel("Editor")
        textView.setAccessibilityIdentifier("editor.textView")

        // Soft wrap. TextKit 2 does not draw reliably with an unbounded (non-wrapping) container width,
        // so the container tracks the view width. A no-wrap mode can return once it is proven stable.
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = theme.background
        scrollView.documentView = textView
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = Preferences.lineNumbers
        preferencesObserver = NotificationCenter.default.addObserver(
            forName: PreferencesObserver.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPreferences() }
        }

        textView.delegate = self

        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.ruler.needsDisplay = true
                self?.highlighter?.highlightVisible()
                self?.intelligence.scrolled()
            }
        }
    }

    /// Settings changed while this file is open: apply them now, without touching the text, undo or dirty state.
    private func applyPreferences() {
        textView.tabWidth = Preferences.tabSize
        textView.insertSpaces = Preferences.insertSpaces
        scrollView.rulersVisible = Preferences.lineNumbers
        let font = Preferences.editorFont()
        guard font != theme.font else { return }
        theme.font = font
        ruler.theme = theme
        textView.typingAttributes[.font] = font
        // Directly on the storage: an attribute-only change that never reaches undo or the dirty flag.
        if let storage = textView.textStorage {
            storage.beginEditing()
            storage.addAttribute(.font, value: font, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        ruler.updateThickness(lineCount: lineIndex.lineCount)
        highlighter?.invalidateAll()
        highlighter?.highlightVisible()
    }

    // MARK: - Text access

    var text: String { textView.string }

    /// Replaces all text (e.g. reload from disk). Clears undo, since old undo ranges no longer apply.
    func replaceAllText(_ text: String) {
        let selection = textView.selectedRange()
        textView.string = text
        undo.removeAllActions()
        cachedIndex = nil
        pendingEdits.removeAll()
        textView.setSelectedRange(lineIndex.clamp(NSRange(location: selection.location, length: 0)))
        ruler.updateThickness(lineCount: lineIndex.lineCount)
        ruler.needsDisplay = true
        highlighter?.invalidateAll()
        highlighter?.highlightVisible()
    }

    /// Applies several edits (offsets refer to the text before any of them) as ordinary, undoable typing.
    @discardableResult
    func applyEdits(_ edits: [(range: NSRange, text: String)]) -> Bool {
        let prepared = edits.map { (range: lineIndex.clamp($0.range), text: $0.text) }.sorted { $0.range.location > $1.range.location }
        // One undo step for the whole batch (a rename touching twenty places is undone with a single ⌘Z).
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        for edit in prepared {
            guard textView.shouldChangeText(in: edit.range, replacementString: edit.text) else { return false }
            textView.textStorage?.replaceCharacters(in: edit.range, with: edit.text)
            textView.didChangeText()
        }
        return true
    }

    /// Moves the caret to a one-based line number and reveals it.
    func goTo(line: Int, column: Int = 1) {
        let offset = lineIndex.offset(of: TextPosition(line: line - 1, character: max(column - 1, 0)))
        let range = NSRange(location: offset, length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: - Diagnostics

    /// Shows squiggles via the overlay (never touches text storage or layout).
    func applyDiagnostics(_ diagnostics: [Diagnostic]) {
        guard diagnostics != overlay.diagnostics else { return }
        overlay.diagnostics = diagnostics
    }

    /// Converts a (clamped) `NSRange` into a TextKit 2 range.
    func textRange(for range: NSRange) -> NSTextRange? {
        guard let contentManager = textView.textLayoutManager?.textContentManager else { return nil }
        let safe = lineIndex.clamp(range)
        let documentStart = contentManager.documentRange.location
        guard let start = contentManager.location(documentStart, offsetBy: safe.location),
              let end = contentManager.location(start, offsetBy: safe.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    func focus() {
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: - Language helpers

    var languageService: LanguageService? { document?.languageProvider?() }

    /// The identifier (letters, digits, `_`, `$`) containing or just before `offset`; length 0 if there is none.
    func wordRange(at offset: Int) -> NSRange {
        Self.identifierRange(in: textView.string as NSString, at: offset)
    }

    nonisolated static func identifierRange(in text: NSString, at offset: Int) -> NSRange {
        let length = text.length
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        var start = min(max(offset, 0), length)
        // On the boundary after a word, the word still counts (caret at `foo|`).
        if start == length || !isIdentifier(text.character(at: start)) {
            guard start > 0, isIdentifier(text.character(at: start - 1)) else { return NSRange(location: start, length: 0) }
            start -= 1
        }
        var end = start + 1
        while start > 0, isIdentifier(text.character(at: start - 1)) { start -= 1 }
        while end < length, isIdentifier(text.character(at: end)) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    nonisolated static func isIdentifier(_ unit: unichar) -> Bool {
        if unit == 0x5F || unit == 0x24 { return true } // _ $
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// A character range's rectangle in the editor container's coordinates (where popups live).
    func rectInContainer(forCharacterRange range: NSRange) -> (container: NSView, rect: NSRect)? {
        guard let container = scrollView.superview, let window = textView.window else { return nil }
        var actual = NSRange()
        let screenRect = textView.firstRect(forCharacterRange: range, actualRange: &actual)
        guard screenRect != .zero else { return nil }
        return (container, container.convert(window.convertFromScreen(screenRect), from: nil))
    }

    // MARK: - NSTextViewDelegate

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    /// Every edit (typing, paste, undo, completion) passes through here first, while the old line index is valid.
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        // nil means an attribute-only change: the text (and so the colours) stay as they are.
        if let replacementString {
            // Earlier edits of this same change have already been applied to the text by now.
            applyPendingEdits()
            completion.willReplace(affectedCharRange, with: replacementString)
            highlighter?.willReplace(affectedCharRange, with: replacementString)
            pendingEdits.append((affectedCharRange, Array(replacementString.utf16)))
            editsAnnounced = true
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        updateLineIndex()
        highlighter?.highlightVisible()
        ruler.updateThickness(lineCount: lineIndex.lineCount)
        ruler.needsDisplay = true
        overlay.needsDisplay = true
        intelligence.hideHover()
        onTextChange?()
        if !textView.isTyping && !textView.applyingCompletion { completion.textDidChange() }
    }

    /// Brings the line index up to date with announced edits, in place. If the result disagrees with the real
    /// text (an edit that bypassed `shouldChangeTextIn`), it is rebuilt and highlighting starts over.
    private func applyPendingEdits() {
        guard !pendingEdits.isEmpty else { return }
        guard var index = cachedIndex else {
            pendingEdits.removeAll()
            return
        }
        let length = (textView.string as NSString).length
        let expected = pendingEdits.reduce(index.length) { $0 - $1.range.length + $1.text.count }
        // Read mid-edit (announced but not yet in the text): the old index still matches the old text.
        if length == index.length && expected != length { return }
        defer { pendingEdits.removeAll() }
        for edit in pendingEdits { index.replace(edit.range, with: edit.text) }
        if index.length == length {
            cachedIndex = index
        } else {
            cachedIndex = nil
            highlighter?.invalidateAll()
        }
    }

    private func updateLineIndex() {
        // Announced edits may already have been applied by an earlier reader (selection change); only a change
        // that never passed through `shouldChangeTextIn` needs a full rebuild.
        defer { editsAnnounced = false }
        if editsAnnounced {
            applyPendingEdits()
            if let cachedIndex, cachedIndex.length == (textView.string as NSString).length { return }
        }
        pendingEdits.removeAll()
        cachedIndex = nil
        highlighter?.invalidateAll()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        let position = lineIndex.position(at: textView.selectedRange().location)
        ruler.needsDisplay = true
        onSelectionChange?(position)
        if !textView.isTyping { completion.selectionDidChange() }
        intelligence.selectionDidChange()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if completion.handle(commandSelector) { return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)), intelligence.escape() { return true }
        return false
    }

    isolated deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
    }
}
