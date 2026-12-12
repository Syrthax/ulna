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
        if !hasMarkedText() { completion?.didType(text) }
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
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { completion?.hide() }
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
