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
    private var hoverTracking: NSTrackingArea?
    private var contextOffset: Int?
    /// True while a completion inserts text, so the insertion isn't treated as typing.
    var applyingCompletion = false
    /// True during a keyboard insertion; the editor skips its generic change handling for completion.
    private(set) var isTyping = false

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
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

    override func mouseMoved(with event: NSEvent) {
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

    /// ⌘-click on a symbol goes to its definition.
    override func mouseDown(with event: NSEvent) {
        intelligence?.hideHover()
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, event.clickCount == 1, language != .plaintext,
           let hit = intelligence?.identifier(at: convert(event.locationInWindow, from: nil)) {
            onCommand?(.definition, hit.offset)
            return
        }
        super.mouseDown(with: event)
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
        apply(assist.newline(in: string as NSString, selection: selectedRange()))
    }

    /// ⇧⇥ walks back through snippet placeholders, otherwise outdents as usual.
    override func insertBacktab(_ sender: Any?) {
        if completion?.advanceSnippet(forward: false) == true { return }
        super.insertBacktab(sender)
    }

    override func insertTab(_ sender: Any?) {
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
