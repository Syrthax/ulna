import AppKit
import Observation
import SwiftUI
import UlnaCore
import UlnaHost
import UlnaLSP

extension Notification.Name {
    /// Posted after an extension is installed or removed, so running hosts reload.
    static let ulnaExtensionsChanged = Notification.Name("dev.ulna.extensionsChanged")
}

/// A question an extension asked the user (message with buttons, quick pick, input box).
struct HostPrompt: Identifiable {
    enum Kind {
        case message(severity: String, text: String, buttons: [String])
        case pick(placeholder: String, items: [String], many: Bool)
        case input(prompt: String, value: String, placeholder: String)
    }

    let id = UUID()
    let kind: Kind
    let reply: (JSONValue) -> Void
}

struct HostExtensionStatus: Equatable {
    var state: String
    var message: String?
}

/// One window's extension host: starts it, forwards documents, and turns its events into UI state.
@MainActor
@Observable
final class ExtensionHostModel {
    private(set) var state = HostState.stopped
    private(set) var nodeVersion = ""
    /// Why extensions can't run (no Node.js, too old). `nil` when fine or when nothing is installed.
    private(set) var problem: String?
    private(set) var extensions: [HostExtension] = []
    private(set) var commands: [HostCommand] = []
    private(set) var extensionStatus: [String: HostExtensionStatus] = [:]
    private(set) var statusItems: [String: (item: HostStatusItem, visible: Bool)] = [:]
    private(set) var log: [String] = []
    private(set) var prompts: [HostPrompt] = []
    private var diagnosticsByOwner: [String: [URL: [Diagnostic]]] = [:]
    private(set) var diagnosticsRevision = 0

    var openFile: ((URL) -> Void)?
    var showToast: ((Toast) -> Void)?

    @ObservationIgnored private var client: ExtensionHostClient?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var settings: [String: JSONValue] = [:]
    @ObservationIgnored private var openDocuments: [String: (language: String, version: Int, text: String)] = [:]
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let maxLogLines = 2000

    init() {
        observer = NotificationCenter.default.addObserver(forName: .ulnaExtensionsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        }
    }

    var prompt: HostPrompt? { prompts.first }
    var visibleStatusItems: [HostStatusItem] {
        statusItems.values.filter(\.visible).map(\.item).sorted { ($0.isLeft ? 0 : 1, -$0.priority, $0.id) < ($1.isLeft ? 0 : 1, -$1.priority, $1.id) }
    }
    var logText: String { log.joined() }

    func diagnostics(for url: URL) -> [Diagnostic] {
        diagnosticsByOwner.values.flatMap { $0[url.standardizedFileURL] ?? [] }
    }

    // MARK: - Lifecycle

    func start(root: URL?) {
        self.root = root
        stopClient()
        resetState()
        let store = ExtensionStore()
        guard !store.installed().isEmpty else { state = .stopped; return }
        state = .starting
        eventTask = Task { [weak self] in
            guard let self else { return }
            guard let node = await NodeLocator.locate() else {
                self.problem = "Node.js was not found. Install Node 18 or newer (for example “brew install node”) to run extensions."
                self.state = .stopped
                return
            }
            guard (await NodeLocator.majorVersion(of: node) ?? 0) >= NodeLocator.minimumMajorVersion else {
                self.problem = "Extensions need Node.js \(NodeLocator.minimumMajorVersion) or newer."
                self.state = .stopped
                return
            }
            guard let script = Bundle.main.url(forResource: "host", withExtension: "js") else {
                self.problem = "The extension host script is missing from the app."
                self.state = .stopped
                return
            }
            let client = ExtensionHostClient(
                configuration: HostConfiguration(
                    nodeURL: node, scriptURL: script, extensionsRoot: store.root,
                    dataRoot: store.root.deletingLastPathComponent().appendingPathComponent("extension-data"),
                    workspaceFolder: root, settings: self.settings
                ),
                requestHandler: { [weak self] method, params in
                    guard let self else { return .failure(.cancelled) }
                    return await self.handleRequest(method, params)
                }
            )
            self.client = client
            for (uri, doc) in self.openDocuments { await client.openDocument(uri: uri, languageId: doc.language, version: doc.version, text: doc.text) }
            await client.start()
            for await event in client.events { self.handle(event) }
        }
    }

    func restart() { if root != nil || client != nil { start(root: root) } }

    func shutdown() {
        let client = client
        stopClient()
        Task { await client?.shutdown() }
    }

    private func stopClient() {
        eventTask?.cancel()
        eventTask = nil
        let old = client
        client = nil
        Task { await old?.shutdown() }
        for prompt in prompts { prompt.reply(.null) }
        prompts = []
    }

    private func resetState() {
        problem = nil
        extensions = []
        commands = []
        extensionStatus = [:]
        statusItems = [:]
        diagnosticsByOwner = [:]
        diagnosticsRevision += 1
        nodeVersion = ""
    }

    // MARK: - Documents

    private func uri(_ document: EditorDocument) -> String { document.url.absoluteString }

    func didOpen(_ document: EditorDocument) {
        let key = uri(document)
        openDocuments[key] = (document.language.rawValue, document.version, document.text)
        let language = document.language.rawValue, version = document.version, text = document.text
        guard let client else { return }
        Task { await client.openDocument(uri: key, languageId: language, version: version, text: text) }
    }

    func didChange(_ document: EditorDocument) {
        let key = uri(document)
        guard openDocuments[key] != nil else { return }
        let version = document.version, text = document.text
        openDocuments[key] = (document.language.rawValue, version, text)
        guard let client else { return }
        Task { await client.changeDocument(uri: key, version: version, text: text) }
    }

    func didSave(_ document: EditorDocument) {
        let text = document.text
        guard let client else { return }
        Task { await client.saveDocument(uri: uri(document), text: text) }
    }

    func didClose(_ document: EditorDocument) {
        let key = uri(document)
        openDocuments[key] = nil
        guard let client else { return }
        Task { await client.closeDocument(uri: key) }
    }

    // MARK: - Features

    func run(_ command: String) {
        guard let client else { return }
        Task {
            do { _ = try await client.execute(command: command) } catch {
                let message = (error as? RPCError)?.message ?? String(describing: error)
                showToast?(Toast(title: "Extension command failed", message: message))
            }
        }
    }

    func hover(for document: EditorDocument, at position: TextPosition) async -> String? {
        guard let client else { return nil }
        let parts = await client.hover(uri: uri(document), line: position.line, character: position.character)
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    func clearLog() { log = [] }

    /// Saves the log next to the app's other logs and returns the file, so it can open in the editor.
    func exportLog() -> URL? {
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Ulna")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("extension-host.log")
        do { try logText.write(to: file, atomically: true, encoding: .utf8); return file } catch { return nil }
    }

    // MARK: - Events

    private func handle(_ event: ExtensionHostEvent) {
        switch event {
        case .state(let new):
            state = new
            if case .failed(let reason) = new { problem = reason }
            if new == .restarting { statusItems = [:] }
        case .loaded(let list, let all, let node):
            extensions = list
            commands = all
            nodeVersion = node
        case .extensionStatus(let id, let state, let message):
            extensionStatus[id] = HostExtensionStatus(state: state, message: message)
        case .statusItem(let item, let visible):
            statusItems[item.id] = (item, visible)
        case .statusItemRemoved(let id):
            statusItems[id] = nil
        case .diagnostics(let uri, let owner, let items):
            guard let url = URL(string: uri)?.standardizedFileURL else { return }
            diagnosticsByOwner[owner, default: [:]][url] = items.isEmpty ? nil : items.sorted { $0.range.start < $1.range.start }
            diagnosticsRevision += 1
        case .output(let channel, let text):
            appendLog(channel: channel, text: text)
        case .setting(let key, let value):
            settings[key] = value
        }
    }

    private func appendLog(channel: String, text: String) {
        let line = text.hasSuffix("\n") ? text : text + "\n"
        log.append("[\(channel)] \(line)")
        if log.count > maxLogLines { log.removeFirst(log.count - maxLogLines) }
    }

    // MARK: - Requests from extensions

    private func handleRequest(_ method: String, _ params: JSONValue?) async -> Result<JSONValue, RPCError> {
        let params = params ?? .null
        switch method {
        case "window/showMessage":
            let buttons = (params["items"]?.array ?? []).compactMap(\.string)
            let text = params["message"]?.string ?? ""
            let severity = params["severity"]?.string ?? "info"
            if buttons.isEmpty {
                showToast?(Toast(
                    title: severity == "error" ? "Extension error" : "Extension", message: text,
                    symbol: severity == "info" ? "info.circle.fill" : severity == "warning" ? "exclamationmark.triangle.fill" : "xmark.octagon.fill",
                    tint: severity == "info" ? .accentColor : severity == "warning" ? .orange : .red
                ))
                return .success(.null)
            }
            return .success(await ask(.message(severity: severity, text: text, buttons: buttons)))
        case "window/showQuickPick":
            let items = (params["items"]?.array ?? []).compactMap(\.string)
            return .success(await ask(.pick(placeholder: params["placeHolder"]?.string ?? "Select an item", items: items, many: params["canPickMany"]?.bool ?? false)))
        case "window/showInputBox":
            return .success(await ask(.input(prompt: params["prompt"]?.string ?? "", value: params["value"]?.string ?? "", placeholder: params["placeHolder"]?.string ?? "")))
        case "window/openDocument":
            if let text = params["uri"]?.string, let url = URL(string: text), url.isFileURL { openFile?(url) }
            return .success(.null)
        case "env/openExternal":
            if let text = params["url"]?.string, let url = URL(string: text), ["http", "https", "mailto"].contains(url.scheme ?? "") {
                NSWorkspace.shared.open(url)
                return .success(.bool(true))
            }
            return .success(.bool(false))
        case "env/clipboardRead":
            return .success(.string(NSPasteboard.general.string(forType: .string) ?? ""))
        case "env/clipboardWrite":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(params["text"]?.string ?? "", forType: .string)
            return .success(.null)
        case "commands/executeBuiltin":
            return .success(builtin(params["command"]?.string ?? "", params["args"]?.array ?? []))
        default:
            return .failure(.methodNotFound(method))
        }
    }

    /// The few VS Code built-in commands extensions commonly call. Unknown ones do nothing.
    private func builtin(_ command: String, _ args: [JSONValue]) -> JSONValue {
        switch command {
        case "vscode.open":
            if let text = args.first?["path"]?.string ?? args.first?.string {
                let url = text.hasPrefix("file:") ? URL(string: text) : URL(fileURLWithPath: text)
                if let url, url.isFileURL { openFile?(url) }
            }
        case "workbench.action.reloadWindow": restart()
        default: log.append("[Extension Host] Built-in command “\(command)” is not supported in Ulna yet\n")
        }
        return .null
    }

    private func ask(_ kind: HostPrompt.Kind) async -> JSONValue {
        await withCheckedContinuation { continuation in
            prompts.append(HostPrompt(kind: kind) { continuation.resume(returning: $0) })
        }
    }

    /// Called by the sheet; resolves the front prompt.
    func answer(_ value: JSONValue) {
        guard !prompts.isEmpty else { return }
        prompts.removeFirst().reply(value)
    }
}
