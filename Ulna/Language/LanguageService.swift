import Foundation
import Observation
import UlnaCore
import UlnaLSP

/// Connects a workspace's documents to language servers. All server failures are absorbed here:
/// the editor keeps working, and the status bar says what happened.
@MainActor
@Observable
final class LanguageService {
    /// Diagnostics by standardized file URL.
    private(set) var diagnostics: [URL: [Diagnostic]] = [:]
    /// Server status per language, for the status bar.
    private(set) var status: [LanguageID: String] = [:]
    var lastMessage: String?
    /// Every change to a file's diagnostics, so extensions see them too (Error Lens shows them inline).
    @ObservationIgnored var onDiagnostics: ((URL, [Diagnostic]) -> Void)?
    /// Applies an edit a server sends on its own (`workspace/applyEdit`). Set by the workspace.
    @ObservationIgnored var applyEdit: ((WorkspaceEdit) -> Bool)?

    /// The folder the servers work in; definitions outside it count as library code.
    @ObservationIgnored let root: URL
    @ObservationIgnored private let manager: LanguageServerManager
    @ObservationIgnored private var configuredServers: Set<String> = []
    @ObservationIgnored private var changeTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    init(root: URL) {
        self.root = root
        manager = LanguageServerManager(root: root)
        let events = manager.events
        eventTask = Task { [weak self] in
            for await (config, event) in events {
                self?.handle(config: config, event: event)
            }
        }
    }

    func server(for document: EditorDocument) async -> LanguageServer? {
        guard document.language != .plaintext else { return nil }
        await ServerInstaller.shared.prepare()
        guard let server = await manager.server(for: document.language) else { return nil }
        if configuredServers.insert(server.config.id).inserted {
            await server.setApplyEditHandler { [weak self] edit in await self?.performApplyEdit(edit) ?? false }
        }
        return server
    }

    private func performApplyEdit(_ edit: WorkspaceEdit) -> Bool { applyEdit?(edit) ?? false }

    /// Why a language feature has nothing to offer for this document, in words for a message.
    func unavailableReason(for document: EditorDocument) -> String {
        guard document.language != .plaintext else { return "There’s no language support for plain text files." }
        if let status = status[document.language] { return status }
        return "The language server isn’t ready yet."
    }

    // MARK: - Document lifecycle

    func didOpen(_ document: EditorDocument) {
        let url = document.url
        let language = document.language
        let version = document.version
        let text = document.text
        Task {
            var found = await server(for: document)
            // No server yet: install one on first use (announced on the toolbar bell), then try again.
            if found == nil, Preferences.autoInstallServers, let recipe = ServerRegistry.installRecipe(for: language) {
                status[language] = "Installing \(recipe.name) language server…"
                if await ServerInstaller.shared.ensure(recipe) {
                    await manager.retry(language)
                    found = await server(for: document)
                }
            }
            guard let server = found else {
                if language != .plaintext {
                    status[language] = ServerRegistry.installHint(for: language).map { "No language server — \($0)" }
                        ?? "No language server"
                }
                return
            }
            await server.open(url, languageID: language, version: version, text: text)
        }
    }

    /// Debounced: servers get the latest text 150 ms after typing pauses.
    func didChange(_ document: EditorDocument) {
        changeTasks[document.id]?.cancel()
        changeTasks[document.id] = Task { [weak document, weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let document, let self else { return }
            await self.flush(document)
        }
    }

    /// Sends any pending change immediately (before completion, hover, save).
    func flush(_ document: EditorDocument) async {
        changeTasks[document.id]?.cancel()
        changeTasks[document.id] = nil
        guard let server = await server(for: document) else { return }
        await server.change(document.url, version: document.version, text: document.text)
    }

    func didSave(_ document: EditorDocument) {
        Task {
            await flush(document)
            await server(for: document)?.didSave(document.url)
        }
    }

    func didClose(_ document: EditorDocument) {
        changeTasks.removeValue(forKey: document.id)?.cancel()
        diagnostics[document.url] = nil
        onDiagnostics?(document.url, [])
        let url = document.url
        Task { await server(for: document)?.close(url) }
    }

    func shutdown() {
        eventTask?.cancel()
        let manager = manager
        Task { await manager.shutdown() }
    }

    // MARK: - Features

    func inlayHints(_ document: EditorDocument, in span: TextSpan) async -> [InlayHint] {
        await withServer(document) { await $0.inlayHints(document.url, in: span) } ?? []
    }

    func hover(_ document: EditorDocument, at position: TextPosition) async -> String? {
        await withServer(document) { await $0.hover(document.url, at: position) } ?? nil
    }

    /// Runs `body` against the document's server after sending any pending edit. Nil when there's no server.
    private func withServer<T: Sendable>(_ document: EditorDocument, _ body: (LanguageServer) async -> T) async -> T? {
        await flush(document)
        guard let server = await server(for: document) else { return nil }
        return await body(server)
    }

    func supports(_ provider: String, for document: EditorDocument) async -> Bool {
        await withServer(document) { await $0.supports(provider) } ?? false
    }

    func definition(_ document: EditorDocument, at position: TextPosition) async -> [Location] {
        await withServer(document) { await $0.definition(document.url, at: position) } ?? []
    }

    func declaration(_ document: EditorDocument, at position: TextPosition) async -> [Location] {
        await withServer(document) { await $0.declaration(document.url, at: position) } ?? []
    }

    func typeDefinition(_ document: EditorDocument, at position: TextPosition) async -> [Location] {
        await withServer(document) { await $0.typeDefinition(document.url, at: position) } ?? []
    }

    func implementation(_ document: EditorDocument, at position: TextPosition) async -> [Location] {
        await withServer(document) { await $0.implementation(document.url, at: position) } ?? []
    }

    func references(_ document: EditorDocument, at position: TextPosition) async -> [Location] {
        await withServer(document) { await $0.references(document.url, at: position) } ?? []
    }

    func prepareRename(_ document: EditorDocument, at position: TextPosition) async -> RenameTarget? {
        await withServer(document) { await $0.prepareRename(document.url, at: position) } ?? nil
    }

    func rename(_ document: EditorDocument, at position: TextPosition, to name: String) async -> WorkspaceEdit? {
        await withServer(document) { await $0.rename(document.url, at: position, to: name) } ?? nil
    }

    func signatureHelp(_ document: EditorDocument, at position: TextPosition, trigger: String?, isRetrigger: Bool) async
        -> SignatureHelp? {
        await withServer(document) {
            await $0.signatureHelp(document.url, at: position, triggerCharacter: trigger, isRetrigger: isRetrigger)
        } ?? nil
    }

    func signatureTriggers(for document: EditorDocument) async -> Set<String> {
        await withServer(document) { await $0.signatureTriggerCharacters } ?? []
    }

    func codeActions(_ document: EditorDocument, range: TextSpan, diagnostics: [Diagnostic]) async -> [CodeAction] {
        await withServer(document) { await $0.codeActions(document.url, range: range, diagnostics: diagnostics) } ?? []
    }

    func resolve(_ action: CodeAction, for document: EditorDocument) async -> CodeAction {
        await withServer(document) { await $0.resolve(action) } ?? action
    }

    func execute(_ command: CodeAction.ServerCommand, for document: EditorDocument) async {
        _ = await withServer(document) { await $0.execute(command) }
    }

    /// The server's formatting edits for the whole document or `range`; nil if it can't format.
    func format(_ document: EditorDocument, range: TextSpan?, tabSize: Int, insertSpaces: Bool) async -> [TextEdit]? {
        await withServer(document) { server -> [TextEdit]? in
            if let range, await server.supports("documentRangeFormattingProvider") {
                return await server.rangeFormatting(document.url, range: range, tabSize: tabSize, insertSpaces: insertSpaces)
            }
            return await server.formatting(document.url, tabSize: tabSize, insertSpaces: insertSpaces)
        } ?? nil
    }

    func documentSymbols(_ document: EditorDocument) async -> [SymbolItem] {
        await withServer(document) { await $0.documentSymbols(document.url) } ?? []
    }

    /// Symbols matching `query` from every running server.
    func workspaceSymbols(matching query: String) async -> [SymbolItem] {
        var all: [SymbolItem] = []
        for server in await manager.allServers() { all += await server.workspaceSymbols(matching: query) }
        return all.enumerated().map { index, item in
            SymbolItem(
                id: index, name: item.name, detail: item.detail, kind: item.kind, uri: item.uri, position: item.position,
                container: item.container, depth: item.depth
            )
        }
    }

    /// Tells every running server about files created (1), changed (2) or deleted (3) behind its back.
    func filesChanged(_ urls: [URL], type: Int) {
        let changes = urls.map { (url: $0, type: type) }
        let manager = manager
        Task {
            for server in await manager.allServers() { await server.filesChanged(changes) }
        }
    }

    // MARK: - Events

    private func handle(config: ServerConfig, event: LanguageServerEvent) {
        switch event {
        case .diagnostics(let url, _, let items):
            let sorted = items.sorted { $0.range.start < $1.range.start }
            diagnostics[url.standardizedFileURL] = sorted
            onDiagnostics?(url.standardizedFileURL, sorted)
        case .state(let state):
            for language in config.languages {
                status[language] = state == .running ? config.name : "\(config.name): \(state.label)"
            }
            if case .failed(let reason) = state { lastMessage = "\(config.name) stopped: \(reason)" }
        case .message(let text):
            lastMessage = text
        }
    }
}
