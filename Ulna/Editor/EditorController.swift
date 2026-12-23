import AppKit
import UlnaCore
import UlnaHost
import UlnaLSP

/// Owns one document's scroll view, text view, gutter and undo stack.
/// One controller per open document, so switching tabs never mixes undo history or selection.
@MainActor
final class EditorController: NSObject, NSTextViewDelegate, @preconcurrency NSTextContentStorageDelegate {
    let scrollView: NSScrollView
    let textView: UlnaTextView
    let ruler: LineNumberRulerView
    let undo = UndoManager()
    private(set) var theme: EditorTheme
    weak var document: EditorDocument? { didSet { updateAccessibility() } }

    /// Called after every user edit (the text has already changed).
    var onTextChange: (() -> Void)?
    var onSelectionChange: ((TextPosition) -> Void)?
    var onSelectionSpanChange: ((TextSpan) -> Void)?
    var onFirstVisibleLineChange: ((Int) -> Void)?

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
    let minimap = MinimapView(frame: .zero)
    /// Text hidden by code folding: whole lines, sorted. Adjusted as the text changes; a fold the user edits into opens.
    private(set) var foldedRanges: [NSRange] = []
    /// Where the text differs from the committed version, for the gutter. Set by the workspace.
    var changeRegions: [LineChangeRegion] = []
    /// Merge-conflict blocks in the text.
    var conflicts: [ConflictBlock] = []
    /// The text as it was before a change arrived from disk (an AI tool, a formatter, git), while the user is still
    /// reviewing it. Nil when there is nothing to review.
    var reviewBase: String?
    /// What differs between `reviewBase` and the text now.
    var reviewRegions: [LineChangeRegion] = []
    var reviewTask: Task<Void, Never>?
    lazy var reviewBar = ReviewBar()
    /// Zero-based lines with a breakpoint, and those the debugger couldn't bind. Set by the workspace.
    var breakpointLines: Set<Int> = [] { didSet { if breakpointLines != oldValue { ruler.needsDisplay = true } } }
    var unverifiedBreakpoints: Set<Int> = [] { didSet { if unverifiedBreakpoints != oldValue { ruler.needsDisplay = true } } }
    /// Where the debugger is paused in this file (zero-based), highlighted across the editor.
    var executionLine: Int? {
        didSet {
            guard executionLine != oldValue else { return }
            ruler.needsDisplay = true
            overlay.needsDisplay = true
        }
    }
    /// Git blame for the caret's line, drawn faintly after its text.
    var blameAnnotation: (line: Int, text: String)? {
        didSet {
            guard blameAnnotation?.line != oldValue?.line || blameAnnotation?.text != oldValue?.text else { return }
            overlay.needsDisplay = true
        }
    }
    /// Decorations from extensions (Error Lens, GitLens…), drawn by the overlay.
    var extensionDecorations: [ExtensionDecoration] = []
    /// Code lenses shown above lines, and the lines that have room made for them.
    var codeLenses: [HostCodeLens] = []
    var onCodeLensClick: ((HostCodeLens) -> Void)?
    /// Hovers and completions from extensions (Tailwind, spell checkers…), merged with the language server's.
    var extensionHover: ((TextPosition) async -> String?)?
    var extensionCompletions: ((TextPosition) async -> [CompletionItem])?
    /// A click in the gutter's number area (zero-based line): toggles a breakpoint.
    var onGutterClick: ((Int) -> Void)?
    /// An edit added or removed lines: (edit line, removed line breaks, added line breaks, edit starts at column 0).
    var onLinesShifted: ((Int, Int, Int, Bool) -> Void)?
    private var wrapApplied: Bool?
    private var scrollObserver: NSObjectProtocol?
    private var preferencesObserver: NSObjectProtocol?
    private var themeObserver: NSObjectProtocol?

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
        refreshConflicts()
        ruler.updateThickness(lineCount: lineIndex.lineCount)
        textView.completion = completion
        textView.intelligence = intelligence
        textView.onMultiEdit = { [weak self] edits in self?.applyToSelections(edits) }
        textView.onToggleCursor = { [weak self] offset in self?.toggleCursor(at: offset) }
        textView.onPointerMove = { [weak self] point in
            guard let self else { return false }
            let lens = self.overlay.codeLensAction(at: point)
            self.overlay.hoveredCodeLens = lens?.id
            return lens != nil
        }
        textView.onFoldMarkerClick = { [weak self] point in
            guard let self else { return false }
            if let lens = self.overlay.codeLensAction(at: point) {
                self.onCodeLensClick?(lens)
                return true
            }
            if let hit = self.overlay.conflictAction(at: point) {
                self.resolveConflict(hit.block, as: hit.resolution)
                return true
            }
            guard let fold = self.foldIndex(at: point) else { return false }
            self.unfold(at: fold)
            return true
        }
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
        textView.setAccessibilityHelp("Source code. Use the Code menu for folding, changes and merge conflicts.")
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

        themeObserver = NotificationCenter.default.addObserver(forName: ThemeStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyColors() }
        }

        minimap.controller = self

        textView.delegate = self
        textView.textContentStorage?.delegate = self
        applyWrapping()

        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.ruler.needsDisplay = true
                self?.highlighter?.highlightVisible()
                self?.intelligence.scrolled()
                self?.reportFirstVisibleLine()
                self?.refreshMinimap()
            }
        }
    }

    /// Settings changed while this file is open: apply them now, without touching the text, undo or dirty state.
    private func applyPreferences() {
        applyWrapping()
        textView.tabWidth = Preferences.tabSize
        textView.insertSpaces = Preferences.insertSpaces
        scrollView.rulersVisible = Preferences.lineNumbers
        if let container = scrollView.superview as? EditorContainerView { container.refreshMinimap(for: self) }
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

    /// A colour theme was picked or removed: new editor colours, and syntax colours painted again.
    func applyColors() {
        var fresh = EditorTheme.current()
        fresh.font = theme.font
        theme = fresh
        ruler.theme = fresh
        textView.backgroundColor = fresh.background
        scrollView.backgroundColor = fresh.background
        textView.insertionPointColor = fresh.cursor
        textView.selectedTextAttributes = [.backgroundColor: fresh.selection]
        textView.typingAttributes[.foregroundColor] = fresh.foreground
        // Attribute-only: never reaches undo or the dirty flag.
        if let storage = textView.textStorage {
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: fresh.foreground, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        highlighter?.invalidateAll()
        highlighter?.highlightVisible()
        textView.needsDisplay = true
        ruler.needsDisplay = true
        overlay.needsDisplay = true
        minimap.needsDisplay = true
    }

    // MARK: - Text access

    var text: String { textView.string }

    /// Replaces all text (e.g. reload from disk). Clears undo, since old undo ranges no longer apply.
    func replaceAllText(_ text: String) {
        let selection = textView.selectedRange()
        foldedRanges = []
        textView.string = text
        undo.removeAllActions()
        cachedIndex = nil
        pendingEdits.removeAll()
        textView.setSelectedRange(lineIndex.clamp(NSRange(location: selection.location, length: 0)))
        refreshConflicts()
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
        // While a batch is half applied a line can be briefly very long; the text view scrolls sideways to follow the
        // caret and stays there. Keep the horizontal position the user had.
        let clip = scrollView.contentView
        let originX = clip.bounds.origin.x
        defer {
            undo.endUndoGrouping()
            if clip.bounds.origin.x != originX {
                clip.scroll(to: NSPoint(x: originX, y: clip.bounds.origin.y))
                scrollView.reflectScrolledClipView(clip)
            }
        }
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
        refreshMinimap()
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
            reportLineShift(affectedCharRange, replacementString)
            adjustFolds(forEditOf: affectedCharRange, replacementLength: (replacementString as NSString).length)
            completion.willReplace(affectedCharRange, with: replacementString)
            highlighter?.willReplace(affectedCharRange, with: replacementString)
            pendingEdits.append((affectedCharRange, Array(replacementString.utf16)))
            editsAnnounced = true
        }
        return true
    }

    func reportFirstVisibleLine() {
        guard let onFirstVisibleLineChange else { return }
        let origin = textView.textContainerOrigin
        let top = textView.visibleRect.minY
        let offset = textView.characterIndexForInsertion(at: NSPoint(x: origin.x + 1, y: max(top, origin.y) + 1))
        onFirstVisibleLineChange(lineIndex.line(containing: min(offset, (textView.string as NSString).length)))
    }

    /// Tells the workspace when an edit moves lines, so breakpoints stay on their code.
    private func reportLineShift(_ range: NSRange, _ replacement: String) {
        guard let onLinesShifted, !breakpointLines.isEmpty || executionLine != nil else { return }
        let index = lineIndex
        let safe = index.clamp(range)
        let line = index.line(containing: safe.location)
        let removed = index.line(containing: NSMaxRange(safe)) - line
        let added = LineIndex(replacement as NSString).lineCount - 1
        guard removed != added else { return }
        onLinesShifted(line, removed, added, safe.location == index.contentRange(ofLine: line).location)
    }

    func textDidChange(_ notification: Notification) {
        updateLineIndex()
        highlighter?.highlightVisible()
        ruler.updateThickness(lineCount: lineIndex.lineCount)
        ruler.needsDisplay = true
        overlay.needsDisplay = true
        refreshMinimap()
        refreshConflicts()
        if reviewBase != nil { refreshReview() }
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

    func textView(_ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any] = [:],
                  toAttributes newTypingAttributes: [NSAttributedString.Key: Any] = [:]) -> [NSAttributedString.Key: Any] {
        sanitizedTypingAttributes(newTypingAttributes)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        let selected = textView.selectedRange()
        let position = lineIndex.position(at: selected.location)
        let span = lineIndex.textSpan(of: selected)
        ruler.needsDisplay = true
        revealSelectionInFolds()
        updateSelectionDecorations()
        onSelectionChange?(position)
        onSelectionSpanChange?(span)
        if !textView.isTyping { completion.selectionDidChange() }
        intelligence.selectionDidChange()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if completion.handle(commandSelector) { return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if intelligence.escape() { return true }
            if selectionRanges.count > 1 {
                collapseSelections()
                return true
            }
        }
        return false
    }

    // MARK: - Wrapping

    /// Soft wrap (the default) or one long line per line with a horizontal scroller. Wrapping keeps the container as
    /// wide as the view; no-wrap gives it a very wide but finite width, since TextKit 2 draws unreliably when the
    /// width is unbounded.
    func applyWrapping() {
        let wrap = Preferences.wordWrap
        guard wrapApplied != wrap else { return }
        wrapApplied = wrap
        let width = max(scrollView.contentSize.width, 100)
        if wrap {
            textView.isHorizontallyResizable = false
            textView.autoresizingMask = [.width]
            textView.minSize = .zero
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = true
            textView.textContainer?.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            scrollView.hasHorizontalScroller = false
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        } else {
            let wide: CGFloat = 100_000
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            textView.minSize = NSSize(width: width, height: 0)
            textView.maxSize = NSSize(width: wide, height: CGFloat.greatestFiniteMagnitude)
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: wide, height: CGFloat.greatestFiniteMagnitude)
            scrollView.hasHorizontalScroller = true
        }
        if let layout = textView.textLayoutManager { layout.invalidateLayout(for: layout.documentRange) }
        textView.needsLayout = true
        textView.needsDisplay = true
        ruler.needsDisplay = true
    }

    // MARK: - Selections (multiple cursors)

    var selectionRanges: [NSRange] {
        textView.selectedRanges.map(\.rangeValue)
    }

    func setSelections(_ ranges: [NSRange], reveal: Bool = true) {
        let length = (textView.string as NSString).length
        var seen = Set<String>()
        let cleaned = ranges
            .map { NSRange(location: min(max($0.location, 0), length), length: min($0.length, length - min(max($0.location, 0), length))) }
            .sorted { $0.location < $1.location }
            .filter { seen.insert("\($0.location):\($0.length)").inserted }
        guard !cleaned.isEmpty else { return }
        textView.setSelectedRanges(cleaned.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false)
        if reveal, let last = cleaned.last { textView.scrollRangeToVisible(last) }
    }

    func collapseSelections() {
        if let primary = selectionRanges.last { setSelections([primary]) }
    }

    /// ⌘D: with a caret, selects the word; with a selection, adds the next occurrence of the selected text.
    func addNextOccurrence() {
        let text = textView.string as NSString
        var ranges = selectionRanges
        guard let last = ranges.last else { return }
        if ranges.count == 1, last.length == 0 {
            let word = wordRange(at: last.location)
            if word.length > 0 { setSelections([word]) }
            return
        }
        guard last.length > 0 else { return }
        let needle = text.substring(with: last)
        var from = NSMaxRange(last)
        for pass in 0..<2 {
            let range = pass == 0
                ? NSRange(location: from, length: text.length - from)
                : NSRange(location: 0, length: min(last.location, text.length))
            var searchFrom = range.location
            while searchFrom <= NSMaxRange(range) {
                let found = text.range(of: needle, options: [.literal], range: NSRange(location: searchFrom, length: NSMaxRange(range) - searchFrom))
                if found.location == NSNotFound { break }
                if !ranges.contains(where: { NSIntersectionRange($0, found).length > 0 || $0 == found }) {
                    ranges.append(found)
                    setSelections(ranges)
                    return
                }
                searchFrom = found.location + max(found.length, 1)
            }
            from = 0
        }
    }

    /// ⇧⌘L: every occurrence of the selected text (or the word at the caret).
    func selectAllOccurrences() {
        let text = textView.string as NSString
        guard let primary = selectionRanges.last else { return }
        let target = primary.length > 0 ? primary : wordRange(at: primary.location)
        guard target.length > 0 else { return }
        let needle = text.substring(with: target)
        var found: [NSRange] = []
        var location = 0
        while location < text.length, found.count < 5_000 {
            let range = text.range(of: needle, options: [.literal], range: NSRange(location: location, length: text.length - location))
            if range.location == NSNotFound { break }
            found.append(range)
            location = NSMaxRange(range)
        }
        setSelections(found)
    }

    /// ⌥⌘↑ / ⌥⌘↓: a new cursor on the line above or below each one, in the same column.
    func addCursor(lineOffset: Int) {
        let index = lineIndex
        var ranges = selectionRanges
        for range in selectionRanges {
            let position = index.position(at: range.location)
            let line = position.line + lineOffset
            guard line >= 0, line < index.lineCount else { continue }
            let content = index.contentRange(ofLine: line)
            ranges.append(NSRange(location: content.location + min(position.character, content.length), length: 0))
        }
        setSelections(ranges)
    }

    /// ⌥-click adds (or removes) a cursor at `offset`.
    func toggleCursor(at offset: Int) {
        var ranges = selectionRanges
        if ranges.count > 1, let existing = ranges.firstIndex(where: { $0.length == 0 && $0.location == offset }) {
            ranges.remove(at: existing)
        } else {
            ranges.append(NSRange(location: offset, length: 0))
        }
        setSelections(ranges, reveal: false)
    }

    /// Applies one edit per selection as a single undoable change, leaving a caret after each insertion.
    func applyToSelections(_ edits: [(range: NSRange, text: String)]) {
        let sorted = edits.sorted { $0.range.location < $1.range.location }
        var shift = 0
        var carets: [NSRange] = []
        for edit in sorted {
            let length = (edit.text as NSString).length
            carets.append(NSRange(location: edit.range.location + shift + length, length: 0))
            shift += length - edit.range.length
        }
        guard applyEdits(sorted) else { return }
        setSelections(carets)
    }

    // MARK: - Bracket matching and selection drawing

    /// Redraws what depends on the caret: the matching bracket and extra cursors.
    private func updateSelectionDecorations() {
        let ranges = selectionRanges
        var brackets: [NSRange] = []
        if ranges.count == 1, ranges[0].length == 0,
           let pair = BracketMatcher.match(in: textView.string as NSString, caret: ranges[0].location) {
            brackets = [pair.0, pair.1]
        }
        overlay.update(brackets: brackets, selections: ranges.count > 1 ? ranges : [])
    }

    /// Moves the caret to the bracket matching the one at the caret.
    func jumpToMatchingBracket() {
        guard let caret = selectionRanges.last?.location,
              let pair = BracketMatcher.match(in: textView.string as NSString, caret: caret) else { return }
        let target = pair.1.location
        setSelections([NSRange(location: target < pair.0.location ? target : target + 1, length: 0)])
    }

    // MARK: - Code folding

    func foldState(ofLine line: Int) -> FoldState {
        let index = lineIndex
        guard index.lineStarts.indices.contains(line) else { return .none }
        let text = textView.string as NSString
        if line + 1 < index.lineCount, foldedRanges.contains(where: { $0.location == index.lineStarts[line + 1] }) { return .folded }
        return FoldRanges.isFoldable(line: line, in: text, lineStarts: index.lineStarts, tabWidth: Preferences.tabSize) ? .open : .none
    }

    enum FoldState { case none, open, folded }

    func toggleFold(atLine line: Int) {
        switch foldState(ofLine: line) {
        case .folded: unfold(line: line)
        case .open: fold(line: line)
        case .none: break
        }
    }

    private func fold(line: Int) {
        let index = lineIndex
        guard let hidden = FoldRanges.fold(
            startingAt: line, in: textView.string as NSString, lineStarts: index.lineStarts, tabWidth: Preferences.tabSize
        ) else { return }
        let range = FoldRanges.characterRange(of: hidden, lineStarts: index.lineStarts, length: index.length)
        guard range.length > 0, !foldedRanges.contains(range) else { return }
        foldedRanges.append(range)
        foldedRanges.sort { $0.location < $1.location }
        // A caret inside the hidden text goes to the end of the fold's first line.
        let caret = textView.selectedRange().location
        if NSLocationInRange(caret, range) { textView.setSelectedRange(NSRange(location: max(range.location - 1, 0), length: 0)) }
        foldsChanged()
    }

    private func unfold(line: Int) {
        let index = lineIndex
        guard line + 1 < index.lineCount else { return }
        let start = index.lineStarts[line + 1]
        foldedRanges.removeAll { $0.location == start }
        foldsChanged()
    }

    /// ⌥⌘[ : folds the block at the caret (the nearest enclosing one when the caret's line isn't foldable).
    func foldAtCaret() {
        let index = lineIndex
        let line = index.line(containing: textView.selectedRange().location)
        guard let enclosing = FoldRanges.enclosingFold(
            of: line, in: textView.string as NSString, lineStarts: index.lineStarts, tabWidth: Preferences.tabSize
        ) else { return }
        if foldState(ofLine: enclosing.start) == .open { fold(line: enclosing.start) }
    }

    /// ⌥⌘] : opens the fold at the caret's line, or the one containing it.
    func unfoldAtCaret() {
        let index = lineIndex
        let caret = textView.selectedRange().location
        let line = index.line(containing: caret)
        if foldState(ofLine: line) == .folded { unfold(line: line); return }
        if let containing = foldedRanges.first(where: { NSLocationInRange(caret, $0) }) {
            foldedRanges.removeAll { $0 == containing }
            foldsChanged()
        }
    }

    func foldAll() {
        let index = lineIndex
        let text = textView.string as NSString
        var ranges: [NSRange] = []
        var line = 0
        while line < index.lineCount {
            if let hidden = FoldRanges.fold(startingAt: line, in: text, lineStarts: index.lineStarts, tabWidth: Preferences.tabSize) {
                // Outer folds only: everything inside is already hidden. Skip past it.
                ranges.append(FoldRanges.characterRange(of: hidden, lineStarts: index.lineStarts, length: index.length))
                line = hidden.upperBound + 1
            } else {
                line += 1
            }
            if ranges.count >= 5_000 { break }
        }
        guard !ranges.isEmpty else { return }
        foldedRanges = ranges
        let caret = textView.selectedRange().location
        if let hit = ranges.first(where: { NSLocationInRange(caret, $0) }) {
            textView.setSelectedRange(NSRange(location: max(hit.location - 1, 0), length: 0))
        }
        foldsChanged()
    }

    func unfoldAll() {
        guard !foldedRanges.isEmpty else { return }
        foldedRanges = []
        foldsChanged()
    }

    private func foldsChanged() {
        if let layout = textView.textLayoutManager {
            layout.invalidateLayout(for: layout.documentRange)
            layout.textViewportLayoutController.layoutViewport()
        }
        textView.needsDisplay = true
        ruler.needsDisplay = true
        overlay.needsDisplay = true
        highlighter?.highlightVisible()
    }

    /// The text changed at `range`: folds before it move, folds it touches open, folds after it stay.
    private func adjustFolds(forEditOf range: NSRange, replacementLength: Int) {
        guard !foldedRanges.isEmpty else { return }
        let delta = replacementLength - range.length
        var kept: [NSRange] = []
        for fold in foldedRanges {
            if NSMaxRange(range) < fold.location {
                kept.append(NSRange(location: fold.location + delta, length: fold.length))
            } else if range.location >= NSMaxRange(fold) {
                kept.append(fold)
            }
            // else: the edit touches the fold, so it opens.
        }
        if kept.count != foldedRanges.count {
            DispatchQueue.main.async { [weak self] in self?.foldsChanged() }
        }
        foldedRanges = kept
    }

    /// A caret or selection that lands inside hidden text opens that fold, so what you type is always visible.
    private func revealSelectionInFolds() {
        guard !foldedRanges.isEmpty else { return }
        let ranges = selectionRanges
        let before = foldedRanges.count
        foldedRanges.removeAll { fold in
            ranges.contains { $0.location >= fold.location && $0.location < NSMaxRange(fold) }
        }
        if foldedRanges.count != before { foldsChanged() }
    }

    /// The fold whose "⋯" marker contains `point` (text view coordinates).
    func foldIndex(at point: NSPoint) -> Int? { overlay.foldMarker(at: point) }

    func unfold(at foldIndex: Int) {
        guard foldedRanges.indices.contains(foldIndex) else { return }
        foldedRanges.remove(at: foldIndex)
        foldsChanged()
    }

    // MARK: - NSTextContentStorageDelegate

    /// Folded lines are left out of layout entirely: no height, no drawing, no line numbers.
    func textContentManager(_ manager: NSTextContentManager, shouldEnumerate textElement: NSTextElement,
                            options: NSTextContentManager.EnumerationOptions = []) -> Bool {
        guard !foldedRanges.isEmpty, let start = textElement.elementRange?.location else { return true }
        let offset = manager.offset(from: manager.documentRange.location, to: start)
        return !foldedRanges.contains { offset >= $0.location && offset < NSMaxRange($0) }
    }

    isolated deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
    }
}
