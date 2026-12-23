import AppKit
import SwiftUI
import UlnaCore
import UlnaLSP

/// One row of a list the user picks from in the palette (references, code actions, several definitions).
struct PickerItem: Identifiable {
    let id: Int
    let title: String
    let detail: String
    let symbol: String
    let action: @MainActor () -> Void
}

struct PalettePicker {
    var prompt: String
    var items: [PickerItem]
}

/// A rename waiting for its new name in the palette.
struct RenameRequest {
    let documentID: EditorDocument.ID
    let position: TextPosition
    let placeholder: String
}

/// A place in a file, for Back / Forward.
struct NavigationPoint: Equatable {
    let url: URL
    let position: TextPosition
}

/// What an editor asks the workspace to do at a position (⌘-click, the editor's context menu).
enum EditorCommand: Int {
    case definition, typeDefinition, implementation, references, rename, format, codeActions, signatureHelp
    /// A plain click on a function call: open its definition when that is another file of the project.
    case followCall
}

enum NavigationKind {
    case definition, typeDefinition, implementation, declaration

    var noun: String {
        switch self {
        case .definition: "definition"
        case .typeDefinition: "type definition"
        case .implementation: "implementation"
        case .declaration: "declaration"
        }
    }
}

/// Language-server driven commands: go to definition, references, rename, format, quick fixes, symbols.
///
/// Every command degrades to a short message when there's no server, or the server lacks the feature: nothing here
/// can throw into the editor.
extension WorkspaceModel {
    // MARK: - Messages

    func say(_ title: String, _ message: String = "", symbol: String = "info.circle.fill", tint: Color = .blue) {
        toasts.show(Toast(title: title, message: message, symbol: symbol, tint: tint))
    }

    private struct Context {
        let document: EditorDocument
        let service: LanguageService
        let position: TextPosition
    }

    private func context(in document: EditorDocument? = nil, at position: TextPosition? = nil) -> Context? {
        guard let document = document ?? activeDocument else { return nil }
        guard let service = language else {
            say("Open a folder first", "Language features work inside a folder.")
            return nil
        }
        return Context(document: document, service: service, position: position ?? document.cursor)
    }

    /// True when a server exists for the document; otherwise explains why not.
    private func hasServer(_ context: Context) async -> Bool {
        if await context.service.server(for: context.document) != nil { return true }
        say("No language support", context.service.unavailableReason(for: context.document))
        return false
    }

    /// Runs an editor command (from ⌘-click or the context menu) at `position`.
    func perform(_ command: EditorCommand, in document: EditorDocument, at position: TextPosition?) {
        switch command {
        case .definition: navigate(.definition, in: document, at: position)
        case .typeDefinition: navigate(.typeDefinition, in: document, at: position)
        case .implementation: navigate(.implementation, in: document, at: position)
        case .references: findReferences(in: document, at: position)
        case .rename: renameSymbol()
        case .format: formatDocument()
        case .codeActions: showCodeActions()
        case .signatureHelp: showSignatureHelp()
        case .followCall: followCall(in: document, at: position)
        }
    }

    /// A click on a function call: if its definition is another file of the project, show it in a tab. Silent when
    /// there is no server, no answer, the definition is here, or it is library code (that is for the hover).
    private func followCall(in document: EditorDocument, at position: TextPosition?) {
        guard Preferences.clickToOpenCall, let service = language, let position else { return }
        Task {
            guard await service.server(for: document) != nil else { return }
            let found = await service.definition(document, at: position)
            let root = service.root
            let elsewhere = found.filter {
                $0.uri.isFileURL && $0.uri.standardizedFileURL != document.url
                    && !PackageOrigin.isPackage($0.uri, root: root)
            }
            // The click may have moved on while the server thought; only follow if this tab is still showing.
            guard let target = elsewhere.first, activeDocument === document else { return }
            jump(to: target)
        }
    }

    // MARK: - Go to

    func goToDefinition() { navigate(.definition) }
    func goToTypeDefinition() { navigate(.typeDefinition) }
    func goToImplementation() { navigate(.implementation) }

    func navigate(_ kind: NavigationKind, in document: EditorDocument? = nil, at position: TextPosition? = nil) {
        guard let context = context(in: document, at: position) else { return }
        Task {
            guard await hasServer(context) else { return }
            var locations: [Location]
            switch kind {
            case .definition: locations = await context.service.definition(context.document, at: context.position)
            case .typeDefinition: locations = await context.service.typeDefinition(context.document, at: context.position)
            case .implementation: locations = await context.service.implementation(context.document, at: context.position)
            case .declaration: locations = await context.service.declaration(context.document, at: context.position)
            }
            // A symbol that is its own definition: offer its references, as other editors do.
            if kind == .definition, locations.count == 1, isSamePlace(locations[0], context) {
                findReferences(in: context.document, at: context.position)
                return
            }
            await present(locations, noun: kind.noun, alwaysList: false, for: context)
        }
    }

    private func isSamePlace(_ location: Location, _ context: Context) -> Bool {
        let editor = context.document.editor
        let index = editor.lineIndex
        let range = index.nsRange(of: location.range)
        let caret = index.offset(of: context.position)
        let span = NSRange(location: range.location, length: range.length + 1)
        return location.uri.standardizedFileURL == context.document.url && NSLocationInRange(caret, span)
    }

    func findReferences(in document: EditorDocument? = nil, at position: TextPosition? = nil) {
        guard let context = context(in: document, at: position) else { return }
        Task {
            guard await hasServer(context) else { return }
            let locations = await context.service.references(context.document, at: context.position)
            await present(locations, noun: "reference", alwaysList: true, for: context)
        }
    }

    /// Jumps to a single location, or lists several for the user to pick.
    private func present(_ locations: [Location], noun: String, alwaysList: Bool, for context: Context) async {
        var seen = Set<String>()
        let usable = locations.filter { $0.uri.isFileURL && seen.insert("\($0.uri.path):\($0.range.start)").inserted }
        guard !usable.isEmpty else {
            say("No \(noun) found", "The language server has nothing for “\(word(at: context) ?? "this position")”.")
            return
        }
        if usable.count == 1, !alwaysList {
            jump(to: usable[0])
            return
        }
        let capped = Array(usable.prefix(300))
        let open = Dictionary(
            documents.filter { doc in capped.contains { $0.uri.standardizedFileURL == doc.url } }.map { ($0.url, $0.text) },
            uniquingKeysWith: { first, _ in first }
        )
        let previews = await Task.detached(priority: .userInitiated) { LocationPreview.lines(for: capped, open: open) }.value
        let items = capped.enumerated().map { index, location in
            let url = location.uri.standardizedFileURL
            let line = location.range.start.line + 1
            return PickerItem(
                id: index, title: previews[index].isEmpty ? "Line \(line)" : previews[index],
                detail: "\(relativePath(url)):\(line)", symbol: FileIcon.symbol(for: url),
                action: { [weak self] in self?.jump(to: location) }
            )
        }
        let name = word(at: context).map { "“\($0)”" } ?? "symbol"
        let count = usable.count > capped.count ? "\(capped.count)+" : "\(capped.count)"
        picker = PalettePicker(prompt: "\(count) \(noun)\(capped.count == 1 ? "" : "s") for \(name) — type to filter", items: items)
        palette = .picker
    }

    func jump(to location: Location) {
        recordNavigation()
        reveal(location.uri, at: location.range.start)
    }

    private func word(at context: Context) -> String? {
        let editor = context.document.editor
        let offset = editor.lineIndex.offset(of: context.position)
        let range = editor.wordRange(at: offset)
        guard range.length > 0 else { return nil }
        return (editor.text as NSString).substring(with: range)
    }

    // MARK: - Back / Forward

    private var currentPoint: NavigationPoint? {
        activeDocument.map { NavigationPoint(url: $0.url, position: $0.cursor) }
    }

    func recordNavigation() {
        guard let point = currentPoint else { return }
        if navigationBack.last != point { navigationBack.append(point) }
        if navigationBack.count > 50 { navigationBack.removeFirst() }
        navigationForward.removeAll()
    }

    func goBack() {
        guard let target = navigationBack.popLast() else { return }
        if let current = currentPoint { navigationForward.append(current) }
        reveal(target.url, at: target.position)
    }

    func goForward() {
        guard let target = navigationForward.popLast() else { return }
        if let current = currentPoint { navigationBack.append(current) }
        reveal(target.url, at: target.position)
    }

    // MARK: - Rename

    func renameSymbol() {
        guard let context = context() else { return }
        Task {
            guard await hasServer(context) else { return }
            guard let target = await context.service.prepareRename(context.document, at: context.position) else {
                say("Can’t rename here", "Put the cursor on a symbol the language server can rename.")
                return
            }
            let editor = context.document.editor
            let index = editor.lineIndex
            var placeholder = target.placeholder ?? ""
            if placeholder.isEmpty {
                let range = target.range.map { index.nsRange(of: $0) } ?? editor.wordRange(at: index.offset(of: context.position))
                guard range.length > 0 else {
                    say("Can’t rename here", "Put the cursor on a symbol.")
                    return
                }
                placeholder = (editor.text as NSString).substring(with: index.clamp(range))
            }
            renameRequest = RenameRequest(documentID: context.document.id, position: context.position, placeholder: placeholder)
            palette = .rename
        }
    }

    func commitRename(_ newName: String) {
        guard let request = renameRequest else { return }
        renameRequest = nil
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != request.placeholder,
              let document = documents.first(where: { $0.id == request.documentID }), let service = language else { return }
        Task {
            guard let edit = await service.rename(document, at: request.position, to: name), !edit.isEmpty else {
                say(
                    "Rename failed", "The language server didn’t return any changes.",
                    symbol: "exclamationmark.triangle.fill", tint: .orange
                )
                return
            }
            let files = edit.changes.values.filter { !$0.isEmpty }.count
            guard apply(edit) else { return }
            say(
                "Renamed to “\(name)”",
                "\(edit.editCount) change\(edit.editCount == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s"). Review, then save."
                    + (edit.skippedOperations > 0 ? " File renames weren’t applied." : ""),
                symbol: "checkmark.circle.fill", tint: .green
            )
        }
    }

    // MARK: - Applying edits

    /// Applies a server's edits to open buffers (opening files that aren't open). Nothing is written to disk:
    /// every changed file is an ordinary unsaved tab, so one undo per file reverses it.
    @discardableResult
    func apply(_ edit: WorkspaceEdit) -> Bool {
        let previouslyActive = activeDocumentID
        var failed: [String] = []
        for url in edit.order {
            guard let edits = edit.changes[url], !edits.isEmpty else { continue }
            if !documents.contains(where: { $0.url == url }) { open(url) }
            guard let document = documents.first(where: { $0.url == url }) else {
                failed.append(url.lastPathComponent)
                continue
            }
            let editor = document.editor
            let index = editor.lineIndex
            let converted = edits.map { (range: index.nsRange(of: $0.range), text: $0.newText) }
            // Applied last to first; reversing keeps several inserts at one offset in the server's order.
            if !editor.applyEdits(converted.reversed()) { failed.append(url.lastPathComponent) }
        }
        if let previouslyActive, documents.contains(where: { $0.id == previouslyActive }) { activeDocumentID = previouslyActive }
        if !failed.isEmpty {
            say(
                "Some edits weren’t applied", failed.prefix(3).joined(separator: ", "),
                symbol: "exclamationmark.triangle.fill", tint: .orange
            )
        }
        return failed.isEmpty
    }

    // MARK: - Formatting

    func formatDocument() {
        guard let context = context() else { return }
        Task {
            if !(await formatDocument(context.document)) {
                say("Nothing to format", "No language server or formatter extension changed this file.")
            }
        }
    }

    /// Formats with the language server, falling back to a formatter extension. True when a formatter ran.
    @discardableResult
    func formatDocument(_ document: EditorDocument) async -> Bool {
        if let service = language {
            let editor = document.editor
            let selection = editor.textView.selectedRange()
            let range = selection.length > 0 ? editor.lineIndex.textSpan(of: selection) : nil
            if let edits = await service.format(
                document, range: range, tabSize: Preferences.tabSize, insertSpaces: Preferences.insertSpaces
            ) {
                if !edits.isEmpty { applyFormatting(edits, to: document) }
                return true
            }
        }
        return await extensionHost.format(document)
    }

    private func applyFormatting(_ edits: [TextEdit], to document: EditorDocument) {
        let editor = document.editor
        let caret = document.cursor
        let index = editor.lineIndex
        _ = editor.applyEdits(edits.map { (range: index.nsRange(of: $0.range), text: $0.newText) }.reversed())
        let restored = editor.lineIndex.offset(of: caret)
        editor.textView.setSelectedRange(NSRange(location: restored, length: 0))
    }

    // MARK: - Code actions

    /// Quick fixes and refactorings from the language server and from extensions (ESLint, spell checkers), together.
    func showCodeActions() {
        guard let document = activeDocument else { return }
        let editor = document.editor
        let span = editor.lineIndex.textSpan(of: editor.textView.selectedRange())
        Task {
            var serverActions: [CodeAction] = []
            if let service = language, await service.server(for: document) != nil {
                let overlapping = (language?.diagnostics[document.url] ?? []).filter {
                    $0.range.start <= span.end && span.start <= $0.range.end
                }
                serverActions = await service.codeActions(document, range: span, diagnostics: overlapping)
                    .filter { $0.disabledReason == nil }
                    .sorted { (rank($0), $0.id) < (rank($1), $1.id) }
            }
            let hostActions = await extensionHost.codeActions(for: document, range: span)
            guard !serverActions.isEmpty || !hostActions.isEmpty else {
                say("No code actions", "Nothing to suggest at the cursor.")
                return
            }
            var items = serverActions.enumerated().map { index, action in
                let isRefactor = action.kind?.hasPrefix("refactor") == true
                return PickerItem(
                    id: index, title: action.title, detail: action.kind ?? "",
                    symbol: action.isQuickFix ? "lightbulb" : (isRefactor ? "arrow.triangle.2.circlepath" : "bolt"),
                    action: { [weak self] in self?.run(action, in: document) }
                )
            }
            let offset = items.count
            items += hostActions.enumerated().map { index, action in
                PickerItem(
                    id: offset + index, title: action.title, detail: action.kind ?? "extension",
                    symbol: action.kind?.hasPrefix("quickfix") == true || action.isPreferred ? "lightbulb" : "puzzlepiece.extension",
                    action: { [weak self] in self?.extensionHost.runCodeAction(action.id) }
                )
            }
            picker = PalettePicker(prompt: "Choose a code action", items: items)
            palette = .picker
        }
    }

    private func rank(_ action: CodeAction) -> Int {
        action.isPreferred ? 0 : (action.isQuickFix ? 1 : 2)
    }

    private func run(_ action: CodeAction, in document: EditorDocument) {
        guard let service = language else { return }
        Task {
            let resolved = await service.resolve(action, for: document)
            if resolved.edit == nil, resolved.command == nil {
                say("Nothing to apply", "The language server returned no changes for “\(action.title)”.")
                return
            }
            if let edit = resolved.edit { apply(edit) }
            if let command = resolved.command { await service.execute(command, for: document) }
        }
    }

    // MARK: - Signature help

    func showSignatureHelp() {
        activeDocument?.editor.intelligence.requestSignature(manual: true)
    }

    // MARK: - Symbols

    func goToSymbolInEditor() {
        guard activeDocument != nil else { return }
        palette = .symbols
    }

    func goToSymbolInWorkspace() {
        guard rootURL != nil else { return }
        palette = .workspaceSymbols
    }
}

/// The source line of each location, for the references list. Runs off the main actor.
enum LocationPreview {
    nonisolated static func lines(for locations: [Location], open: [URL: String]) -> [String] {
        var cache: [URL: [Substring]] = [:]
        return locations.map { location in
            let url = location.uri.standardizedFileURL
            if cache[url] == nil {
                var text = open[url]
                if text == nil, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 2_000_000 {
                    text = try? String(contentsOf: url, encoding: .utf8)
                }
                cache[url] = text.map { $0.split(separator: "\n", omittingEmptySubsequences: false) } ?? []
            }
            let lines = cache[url] ?? []
            guard lines.indices.contains(location.range.start.line) else { return "" }
            return String(lines[location.range.start.line]).trimmingCharacters(in: .whitespaces)
        }
    }
}
