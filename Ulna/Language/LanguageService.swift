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

    @ObservationIgnored private let manager: LanguageServerManager
    @ObservationIgnored private var changeTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var eventTask: Task<Void, Never>?

    init(root: URL) {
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
        return await manager.server(for: document.language)
    }

    // MARK: - Document lifecycle

    func didOpen(_ document: EditorDocument) {
        let url = document.url
        let language = document.language
        let version = document.version
        let text = document.text
        Task {
            guard let server = await server(for: document) else {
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
        let url = document.url
        Task { await server(for: document)?.close(url) }
    }

    func shutdown() {
        eventTask?.cancel()
        let manager = manager
        Task { await manager.shutdown() }
    }

    // MARK: - Features

    func hover(_ document: EditorDocument, at position: TextPosition) async -> String? {
        await flush(document)
        return await server(for: document)?.hover(document.url, at: position)
    }

    func definition(_ document: EditorDocument, at position: TextPosition) async -> [Location] {
        await flush(document)
        return await server(for: document)?.definition(document.url, at: position) ?? []
    }

    // MARK: - Events

    private func handle(config: ServerConfig, event: LanguageServerEvent) {
        switch event {
        case .diagnostics(let url, _, let items):
            diagnostics[url.standardizedFileURL] = items.sorted { $0.range.start < $1.range.start }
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
