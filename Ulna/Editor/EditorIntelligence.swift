import AppKit
import UlnaCore
import UlnaLSP

/// Pointer- and typing-driven language features of one editor: hover information (documentation and problems under
/// the pointer) and signature help (parameters while typing a call). Both draw a small glass popup inside the editor.
///
/// Nothing here can disturb editing: requests are cancelled the moment the user does anything else, answers are
/// dropped when stale, and a server that doesn't support a feature simply shows nothing.
@MainActor
final class EditorIntelligence {
    private weak var editor: EditorController?
    private let hoverPopup = InfoPopup(identifier: "editor.hover")
    private let signaturePopup = InfoPopup(identifier: "editor.signatureHelp")

    private var hoverTask: Task<Void, Never>?
    /// The word the pointer is resting on (being loaded or shown).
    private var hoverRange: NSRange?

    private var signatureTask: Task<Void, Never>?
    private var signatureGeneration = 0
    /// A call is being edited: keep the popup in sync as the caret moves.
    private var signatureActive = false
    /// Trigger characters declared by the server; nil until asked, then empty when signature help is unsupported.
    private var signatureTriggers: Set<String>?
    private var lastSignature: SignatureHelp?

    init(editor: EditorController) {
        self.editor = editor
    }

    // MARK: - Words under the pointer

    /// The identifier under `point` (text view coordinates), if the pointer is actually over it.
    func identifier(at point: NSPoint) -> (offset: Int, range: NSRange)? {
        guard let editor else { return nil }
        let textView = editor.textView
        let text = textView.string as NSString
        guard text.length > 0 else { return nil }
        let nearest = textView.characterIndexForInsertion(at: point)
        for candidate in [nearest, nearest - 1] where candidate >= 0 && candidate < text.length {
            guard EditorController.isIdentifier(text.character(at: candidate)) else { continue }
            let range = EditorController.identifierRange(in: text, at: candidate)
            if range.length > 0, rect(of: range, in: textView).insetBy(dx: -1, dy: -2).contains(point) {
                return (candidate, range)
            }
        }
        return nil
    }

    private func rect(of range: NSRange, in textView: NSTextView) -> NSRect {
        guard let window = textView.window else { return .zero }
        var actual = NSRange()
        let screen = textView.firstRect(forCharacterRange: range, actualRange: &actual)
        guard screen != .zero else { return .zero }
        return textView.convert(window.convertFromScreen(screen), from: nil)
    }

    // MARK: - Hover

    /// What the pointer is over for hover purposes: an identifier, or — so every red underline answers — any
    /// character covered by a problem (punctuation, whitespace, an empty range drawn as one character).
    /// The identifier under `point` when it is being called: followed (past spaces) by `(`.
    func callIdentifier(at point: NSPoint) -> (offset: Int, range: NSRange)? {
        guard let editor, let hit = identifier(at: point) else { return nil }
        let text = editor.textView.string as NSString
        var next = hit.range.upperBound
        while next < text.length, text.character(at: next) == 0x20 || text.character(at: next) == 0x09 { next += 1 }
        guard next < text.length, text.character(at: next) == 0x28 else { return nil }
        return hit
    }

    private func hoverTarget(at point: NSPoint) -> (offset: Int, range: NSRange)? {
        if let hit = identifier(at: point) { return hit }
        guard let editor, !editor.overlay.diagnostics.isEmpty || editor.extensionDecorations.contains(where: { $0.hover != nil }) else { return nil }
        let textView = editor.textView
        let text = textView.string as NSString
        guard text.length > 0 else { return nil }
        let nearest = textView.characterIndexForInsertion(at: point)
        for candidate in [nearest, nearest - 1] where candidate >= 0 && candidate < text.length {
            let range = NSRange(location: candidate, length: 1)
            guard rect(of: range, in: textView).insetBy(dx: -1, dy: -2).contains(point) else { continue }
            let position = editor.lineIndex.position(at: candidate)
            if editor.overlay.diagnostics.contains(where: { covers($0, position) }) { return (candidate, range) }
            if !editor.decorationHovers(at: position).isEmpty { return (candidate, range) }
        }
        return nil
    }

    private func covers(_ diagnostic: Diagnostic, _ position: TextPosition) -> Bool {
        guard diagnostic.severity != .hint else { return false }
        if diagnostic.range.start == diagnostic.range.end { return position == diagnostic.range.start }
        return diagnostic.range.start <= position && position < diagnostic.range.end
    }

    func mouseMoved(at point: NSPoint, commandDown: Bool) {
        guard Preferences.hoverInfo, let editor, let document = editor.document, let hit = hoverTarget(at: point) else {
            hideHover()
            return
        }
        // ⌘ over a symbol: it's clickable.
        if commandDown, document.language != .plaintext { NSCursor.pointingHand.set() }
        if hit.range == hoverRange { return }
        hideHover()
        hoverRange = hit.range
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await self?.showHover(for: document, hit: hit)
        }
    }

    private func showHover(for document: EditorDocument, hit: (offset: Int, range: NSRange)) async {
        guard let editor else { return }
        let position = editor.lineIndex.position(at: hit.offset)
        var sections: [InfoSection] = editor.overlay.diagnostics
            .filter { covers($0, position) }
            .sorted { $0.severity < $1.severity }
            .prefix(3)
            .map { diagnostic in
                let tail = [diagnostic.source, diagnostic.code].compactMap { $0 }.joined(separator: " ")
                return .diagnostic(diagnostic.severity, tail.isEmpty ? diagnostic.message : "\(diagnostic.message)  (\(tail))")
            }
        sections += editor.decorationHovers(at: position).prefix(3).map { .markdown($0) }
        let text = editor.text as NSString
        let onWord = hit.offset < text.length && EditorController.isIdentifier(text.character(at: hit.offset))
        if onWord, document.language != .plaintext, let service = editor.languageService,
           let markdown = await service.hover(document, at: position) {
            sections.append(.markdown(markdown))
        }
        if onWord, let extensionHover = editor.extensionHover, let markdown = await extensionHover(position), !markdown.isEmpty {
            sections.append(.markdown(markdown))
        }
        // Library code never opens on click; say where it comes from instead.
        if onWord, document.language != .plaintext, let service = editor.languageService,
           let package = await packageName(of: document, at: position, service: service) {
            sections.append(.markdown("📦 From **\(package)**"))
        }
        guard !Task.isCancelled, hoverRange == hit.range, !sections.isEmpty,
              let target = editor.rectInContainer(forCharacterRange: hit.range) else { return }
        hoverPopup.show(
            sections, in: target.container, anchor: target.rect, preferAbove: false,
            bottomReserve: editor.scrollView.contentInsets.bottom
        )
    }

    private func packageName(of document: EditorDocument, at position: TextPosition, service: LanguageService) async -> String? {
        let found = await service.definition(document, at: position).filter { $0.uri.isFileURL }
        // Any project definition means it is ours; only report when every answer is library code.
        guard !found.isEmpty else { return nil }
        let names = found.map { PackageOrigin.name(of: $0.uri, root: service.root) }
        guard !names.contains(where: { $0 == nil }) else { return nil }
        return names.compactMap { $0 }.first
    }

    func hideHover() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverRange = nil
        hoverPopup.dismiss()
    }

    func mouseExited() { hideHover() }

    // MARK: - Signature help

    /// Typing: a trigger character (`(`, `,`) starts or refreshes signature help.
    func didType(_ text: String) {
        guard let editor, let document = editor.document, document.language != .plaintext else { return }
        if signatureTriggers == nil {
            loadTriggers(for: document)
            if text == "(" || text == "," { requestSignature(trigger: text, manual: false) }
            return
        }
        if signatureTriggers?.contains(text) == true { requestSignature(trigger: text, manual: false) }
    }

    private func loadTriggers(for document: EditorDocument) {
        signatureTriggers = ["(", ","] // provisional, until the server answers
        guard let service = editor?.languageService else { return }
        Task { [weak self] in
            let declared = await service.signatureTriggers(for: document)
            self?.signatureTriggers = declared
        }
    }

    /// The caret moved: while a call is being edited, re-ask so the highlighted parameter follows (and the popup
    /// goes away once the caret has left the call).
    func selectionDidChange() {
        if signatureActive { requestSignature(trigger: nil, manual: false) }
    }

    func requestSignature(trigger: String? = nil, manual: Bool) {
        guard let editor, let document = editor.document, document.language != .plaintext,
              let service = editor.languageService else { return }
        signatureTask?.cancel()
        signatureGeneration += 1
        let generation = signatureGeneration
        let retrigger = signatureActive
        let position = editor.lineIndex.position(at: editor.textView.selectedRange().location)
        signatureTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(manual || trigger != nil ? 30 : 120))
            guard !Task.isCancelled else { return }
            let help = await service.signatureHelp(document, at: position, trigger: trigger, isRetrigger: retrigger)
            guard let self, !Task.isCancelled, generation == self.signatureGeneration else { return }
            guard let help, help.active != nil else {
                self.signatureActive = false
                self.lastSignature = nil
                self.signaturePopup.dismiss()
                return
            }
            self.signatureActive = true
            self.lastSignature = help
            self.showSignature(help)
        }
    }

    private func showSignature(_ help: SignatureHelp) {
        guard let editor, let signature = help.active, editor.textView.window?.isKeyWindow == true else { return }
        let caret = editor.textView.selectedRange().location
        // Anchor on the line above the caret's own line so the popup never covers what's being typed.
        guard let target = editor.rectInContainer(forCharacterRange: NSRange(location: caret, length: 0)) else { return }
        let index = signature.activeParameter ?? help.activeParameter
        let total = help.signatures.count
        let counter = total > 1 ? "\(min(max(help.activeSignature, 0), total - 1) + 1)/\(total)" : nil
        var sections: [InfoSection] = [.signature(label: signature.label, active: help.activeParameterRange, counter: counter)]
        if signature.parameterDocumentation.indices.contains(index), let doc = signature.parameterDocumentation[index] {
            sections.append(.markdown(doc))
        } else if let doc = signature.documentation {
            sections.append(.markdown(doc))
        }
        signaturePopup.show(
            sections, in: target.container, anchor: target.rect, preferAbove: true,
            bottomReserve: editor.scrollView.contentInsets.bottom
        )
    }

    /// Esc closes signature help. Returns true if it was showing.
    func escape() -> Bool {
        guard signatureActive || signaturePopup.isShowing else { return false }
        endSignature()
        return true
    }

    private func endSignature() {
        signatureTask?.cancel()
        signatureGeneration += 1
        signatureActive = false
        lastSignature = nil
        signaturePopup.dismiss()
    }

    // MARK: - Dismissal

    /// The editor scrolled: popups would point at the wrong place. Signature help comes back on the next caret move.
    func scrolled() {
        hideHover()
        signaturePopup.dismiss()
    }

    /// Focus left the editor, or its tab was switched away.
    func dismissAll() {
        hideHover()
        endSignature()
    }
}
