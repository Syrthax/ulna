import AppKit
import UlnaCore

/// Stock TextKit 2 `NSTextView` with a few editor behaviours. No custom layout: AppKit owns layout and drawing.
final class UlnaTextView: NSTextView {
    var tabWidth = 4
    var insertSpaces = true
    var language: LanguageID = .plaintext

    private var assist: EditAssist {
        EditAssist(
            language: language, tabWidth: tabWidth, insertSpaces: insertSpaces,
            autoClosePairs: Preferences.autoClosePairs
        )
    }
    weak var completion: CompletionController?
    /// Hover information and signature help.
    weak var intelligence: EditorIntelligence?
    /// Language commands from ⌘-click and the context menu; the offset is the text position they apply to.
    var onCommand: ((EditorCommand, Int?) -> Void)?
    /// Several cursors: applies one edit per selection as a single undo step.
    var onMultiEdit: (([(range: NSRange, text: String)]) -> Void)?
    var onToggleCursor: ((Int) -> Void)?
    /// A click on a fold's "⋯" marker.
    var onFoldMarkerClick: ((NSPoint) -> Bool)?
    /// The pointer moved; true when it's over something clickable drawn by the overlay (a code lens).
    var onPointerMove: ((NSPoint) -> Bool)?
    /// The user put the keyboard here (click, Tab into it): the split editor makes this pane active.
    var onFocus: (() -> Void)?
    private var hoverTracking: NSTrackingArea?
    private var contextOffset: Int?
    /// True while a completion inserts text, so the insertion isn't treated as typing.
    var applyingCompletion = false
    /// True during a keyboard insertion; the editor skips its generic change handling for completion.
    private(set) var isTyping = false

    /// The selections when there is more than one (several cursors), else nil.
    private var multipleSelections: [NSRange]? {
        let ranges = selectedRanges.map(\.rangeValue)
        return ranges.count > 1 ? ranges : nil
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        if let ranges = multipleSelections, !applyingCompletion, !hasMarkedText(), replacementRange.location == NSNotFound {
            onMultiEdit?(ranges.map { (range: $0, text: text) })
            return
        }
        guard !applyingCompletion else {
            super.insertText(string, replacementRange: replacementRange)
            return
        }
        _ = completion?.commitIfNeeded(before: text)
        isTyping = true
        defer { isTyping = false }
        // Pairs, type-over and outdent apply only to plain keyboard typing at the selection.
        let atSelection = replacementRange.location == NSNotFound || replacementRange == selectedRange()
        if atSelection, !hasMarkedText(), let edit = assist.typing(text, in: self.string as NSString, selection: selectedRange()) {
            apply(edit)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
        if !hasMarkedText() {
            completion?.didType(text)
            intelligence?.didType(text)
        }
    }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    /// A control floating over the text (the change-review bar). While the pointer is on it the text keeps its hands
    /// off the cursor, so the I-beam doesn't show through the buttons.
    weak var floatingControl: NSView?

    private func isOverFloatingControl(_ event: NSEvent) -> Bool {
        if let control = floatingControl, let parent = control.superview,
           control.frame.contains(parent.convert(event.locationInWindow, from: nil)) { return true }
        return isCoveredBySwiftUIOverlay(event)
    }

    /// The find bar and other SwiftUI overlays sit on top of this view, but its tracking areas still see the pointer
    /// underneath, so the I-beam would show through their buttons. Ask the window what is really under the pointer;
    /// text fields keep their own I-beam.
    private func isCoveredBySwiftUIOverlay(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView, let frame = content.superview else { return false }
        guard let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil)) else { return false }
        if hit === self || hit.isDescendant(of: self) { return false }
        // A field in the overlay (e.g. the find field) wants its own text cursor.
        var view: NSView? = hit
        while let current = view {
            if current is NSTextField || current is NSTextView { return false }
            view = current.superview
        }
        return true
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOverFloatingControl(event) { return NSCursor.arrow.set() }
        super.cursorUpdate(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if isOverFloatingControl(event) {
            intelligence?.hideHover()
            return NSCursor.arrow.set()
        }
        if onPointerMove?(convert(event.locationInWindow, from: nil)) == true {
            intelligence?.hideHover()
            return NSCursor.pointingHand.set()
        }
        super.mouseMoved(with: event)
        intelligence?.mouseMoved(
            at: convert(event.locationInWindow, from: nil),
            commandDown: event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        )
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        intelligence?.hideHover()
    }

    /// ⌘-click on a symbol goes to its definition; ⌥-click adds a cursor; a click on "⋯" opens a fold.
    override func mouseDown(with event: NSEvent) {
        intelligence?.hideHover()
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let point = convert(event.locationInWindow, from: nil)
        if modifiers.isEmpty, event.clickCount == 1, onFoldMarkerClick?(point) == true { return }
        if modifiers == .option, event.clickCount == 1 {
            onToggleCursor?(min(characterIndexForInsertion(at: point), (string as NSString).length))
            return
        }
        if modifiers == .command, event.clickCount == 1, language != .plaintext,
           let hit = intelligence?.identifier(at: convert(event.locationInWindow, from: nil)) {
            onCommand?(.definition, hit.offset)
            return
        }
        // A plain click on a function call: place the caret as usual, then (if it was a click, not a drag) offer
        // the definition when it lives in another project file.
        let callOffset = modifiers.isEmpty && event.clickCount == 1 && language != .plaintext && Preferences.clickToOpenCall
            ? intelligence?.callIdentifier(at: point)?.offset : nil
        super.mouseDown(with: event)
        if let callOffset, selectedRange().length == 0 { onCommand?(.followCall, callOffset) }
    }

    // MARK: - Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        // Right-clicking outside the selection puts the caret there first, as other editors do.
        if !NSLocationInRange(index, selectedRange()), index != selectedRange().upperBound {
            setSelectedRange(NSRange(location: min(index, (string as NSString).length), length: 0))
        }
        contextOffset = min(index, (string as NSString).length)
        guard language != .plaintext else { return menu }
        let entries: [(String, EditorCommand)] = [
            ("Go to Definition", .definition), ("Go to Type Definition", .typeDefinition),
            ("Go to Implementations", .implementation), ("Find All References", .references),
        ]
        let more: [(String, EditorCommand)] = [
            ("Rename Symbol…", .rename), ("Quick Fix…", .codeActions), ("Format Document", .format),
        ]
        var position = 0
        for group in [entries, more] {
            for (title, command) in group {
                let item = NSMenuItem(title: title, action: #selector(runContextCommand(_:)), keyEquivalent: "")
                item.target = self
                item.tag = command.rawValue
                menu.insertItem(item, at: position)
                position += 1
            }
            menu.insertItem(.separator(), at: position)
            position += 1
        }
        return menu
    }

    @objc private func runContextCommand(_ sender: NSMenuItem) {
        guard let command = EditorCommand(rawValue: sender.tag) else { return }
        onCommand?(command, contextOffset)
    }

    /// Applies an assist edit as one undoable change, then places the caret.
    private func apply(_ edit: AssistEdit) {
        let ns = string as NSString
        if edit.isCaretMoveOnly {
            setSelectedRange(ns.ulnaClamp(edit.selection))
            return
        }
        super.insertText(edit.text, replacementRange: ns.ulnaClamp(edit.range))
        setSelectedRange((string as NSString).ulnaClamp(edit.selection))
    }

    override func deleteBackward(_ sender: Any?) {
        if let ranges = multipleSelections {
            let ns = string as NSString
            var seen = Set<Int>()
            let edits: [(range: NSRange, text: String)] = ranges.compactMap { range in
                if range.length > 0 { return (range, "") }
                guard range.location > 0 else { return nil }
                let previous = ns.rangeOfComposedCharacterSequence(at: range.location - 1)
                return seen.insert(previous.location).inserted ? (previous, "") : nil
            }
            if !edits.isEmpty { onMultiEdit?(edits) }
            return
        }
        if let edit = assist.deleteBackward(in: string as NSString, selection: selectedRange()) {
            apply(edit)
        } else {
            super.deleteBackward(sender)
        }
    }

    /// ⌥Esc / F5 (AppKit's "complete:") and ⌃Space open suggestions.
    override func complete(_ sender: Any?) {
        completion?.trigger()
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .control, event.charactersIgnoringModifiers == " " {
            completion?.trigger()
            return
        }
        intelligence?.hideHover()
        super.keyDown(with: event)
    }

    /// With several cursors, a pasted block with one line per cursor goes line by line; otherwise it goes to each.
    override func paste(_ sender: Any?) {
        guard let ranges = multipleSelections, !hasMarkedText(),
              let text = NSPasteboard.general.string(forType: .string) else { return super.paste(sender) }
        let lines = text.components(separatedBy: "\n")
        let perCursor = lines.count == ranges.count
        onMultiEdit?(ranges.enumerated().map { (range: $1, text: perCursor ? lines[$0] : text) })
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            completion?.hide()
            intelligence?.dismissAll()
        }
        return resigned
    }

    /// Keeps indentation, indents after an opener, and splits `{|}` onto three lines.
    override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else { return super.insertNewline(sender) }
        if let ranges = multipleSelections {
            let ns = string as NSString
            onMultiEdit?(ranges.map { range in
                // Keep each line's indentation, as a single cursor does.
                let line = ns.lineRange(for: NSRange(location: range.location, length: 0))
                var indent = ""
                var index = line.location
                while index < range.location, let scalar = Unicode.Scalar(ns.character(at: index)), scalar == " " || scalar == "\t" {
                    indent.unicodeScalars.append(scalar)
                    index += 1
                }
                return (range: range, text: "\n" + indent)
            })
            return
        }
        apply(assist.newline(in: string as NSString, selection: selectedRange()))
    }

    /// ⇧⇥ walks back through snippet placeholders, otherwise outdents as usual.
    override func insertBacktab(_ sender: Any?) {
        if completion?.advanceSnippet(forward: false) == true { return }
        super.insertBacktab(sender)
    }

    override func insertTab(_ sender: Any?) {
        if let ranges = multipleSelections {
            let unit = insertSpaces ? String(repeating: " ", count: tabWidth) : "\t"
            onMultiEdit?(ranges.map { (range: $0, text: unit) })
            return
        }
        if completion?.advanceSnippet(forward: true) == true { return }
        guard insertSpaces else { return super.insertTab(sender) }
        let ns = string as NSString
        let caret = ns.ulnaClamp(selectedRange()).location
        let lineStart = ns.lineRange(for: NSRange(location: caret, length: 0)).location
        let column = caret - lineStart
        let count = tabWidth - (column % max(tabWidth, 1))
        insertText(String(repeating: " ", count: max(count, 1)), replacementRange: selectedRange())
    }
}
