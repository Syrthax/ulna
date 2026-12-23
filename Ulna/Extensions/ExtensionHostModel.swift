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
    /// Bumped when an extension sets or clears decorations; editors redraw from `decorations(for:)`.
    private(set) var decorationsRevision = 0
    /// Bumped when an extension says its code lenses changed.
    private(set) var codeLensRevision = 0
    @ObservationIgnored private var serverDiagnostics: [URL: [Diagnostic]] = [:]
    @ObservationIgnored private var decorationStyles: [String: DecorationStyle] = [:]
    @ObservationIgnored private var decorationItems: [URL: [String: [DecorationItem]]] = [:]

    private(set) var containers: [HostViewContainer] = []
    private(set) var webviews: [String: WebviewController] = [:]
    private(set) var panels: [WebviewController] = []
    var activePanelID: String?
    private var trees: [String: ExtensionTreeModel] = [:]
    var terminals: TerminalPanelModel?
    var applyEdits: ((URL, [(range: TextSpan, text: String)]) -> Bool)?
    var reveal: ((URL, Int, Int) -> Void)?
    var openFile: ((URL) -> Void)?
    var showToast: ((Toast) -> Void)?

    @ObservationIgnored private var terminalSessions: [String: TerminalSession] = [:]
    @ObservationIgnored private var resolving: Set<String> = []
    @ObservationIgnored private var client: ExtensionHostClient?
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var settings: [String: JSONValue] = [:]
    @ObservationIgnored private var openDocuments: [String: (language: String, version: Int, text: String)] = [:]
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var preferenceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var appSettings: [String: JSONValue] = ExtensionHostModel.currentAppSettings()
    @ObservationIgnored private let maxLogLines = 2000
    @ObservationIgnored private var changeTasks: [String: PendingChange] = [:]
    @ObservationIgnored private let logFile = HostLogFile()

    init() {
        observer = NotificationCenter.default.addObserver(forName: .ulnaExtensionsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        }
        // Preference and appearance changes reach running extensions as a configuration change, as in VS Code.
        let push: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pushAppSettings() } }
        preferenceObservers = [
            NotificationCenter.default.addObserver(forName: PreferencesObserver.didChange, object: nil, queue: .main, using: push),
            DistributedNotificationCenter.default().addObserver(forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main, using: push),
        ]
    }

    /// Ulna's preferences under the VS Code setting names extensions read: Prettier and EditorConfig read
    /// editor.tabSize/insertSpaces, theme-aware extensions read workbench.colorTheme (the host derives
    /// window.activeColorTheme from it). A value an extension wrote itself wins over these.
    static func currentAppSettings() -> [String: JSONValue] {
        let dark = switch Preferences.appearance {
        case .dark: true
        case .light: false
        case .system: UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
        var values: [String: JSONValue] = [
            "editor.tabSize": .int(Preferences.tabSize),
            "editor.insertSpaces": .bool(Preferences.insertSpaces),
            "editor.fontSize": .number(Preferences.fontSize),
            "editor.wordWrap": .string(Preferences.wordWrap ? "on" : "off"),
            "editor.lineNumbers": .string(Preferences.lineNumbers ? "on" : "off"),
            "editor.formatOnSave": .bool(Preferences.formatOnSave),
            "terminal.integrated.fontSize": .number(Preferences.terminalFontSize),
            "workbench.colorTheme": .string(ThemeStore.shared.selectedColorThemeLabel ?? (dark ? "Default Dark Modern" : "Default Light Modern")),
        ]
        if !Preferences.fontName.isEmpty { values["editor.fontFamily"] = .string(Preferences.fontName) }
        return values
    }

    private var hostSettings: [String: JSONValue] { appSettings.merging(settings) { _, written in written } }

    private func pushAppSettings() {
        let current = Self.currentAppSettings()
        guard current != appSettings else { return }
        appSettings = current
        guard let client else { return }
        let all = hostSettings
        Task { await client.updateSettings(all) }
    }

    var prompt: HostPrompt? { prompts.first }
    var visibleStatusItems: [HostStatusItem] {
        statusItems.values.filter(\.visible).map(\.item).sorted { ($0.isLeft ? 0 : 1, -$0.priority, $0.id) < ($1.isLeft ? 0 : 1, -$1.priority, $1.id) }
    }
    var logText: String { log.joined() }
    var activePanel: WebviewController? { panels.first { $0.id == activePanelID } }
    /// Containers shown as toolbar icons: primary ones, or the secondary-sidebar ones when an extension has no primary.
    /// Extensions with commands but no sidebar view of their own (Live Preview, Prettier, ...): they get a menu icon.
    var commandOnlyExtensions: [HostExtension] {
        let withViews = Set(containers.map(\.extensionID))
        let withCommands = Set(commands.map(\.extensionID))
        return Array(extensions.filter { !withViews.contains($0.id) && withCommands.contains($0.id) }.prefix(6))
    }

    var toolbarContainers: [HostViewContainer] {
        // One icon per extension: its first primary container (or, failing that, its first secondary one).
        var seen = Set<String>()
        var out: [HostViewContainer] = []
        for container in containers.filter({ !$0.secondary }) + containers.filter(\.secondary) where seen.insert(container.extensionID).inserted {
            out.append(container)
        }
        return Array(out.prefix(8))
    }

    /// Every file's diagnostics from every extension.
    var allDiagnostics: [URL: [Diagnostic]] {
        var merged: [URL: [Diagnostic]] = [:]
        for owner in diagnosticsByOwner.values {
            for (url, items) in owner { merged[url, default: []] += items }
        }
        return merged
    }

    /// Every extension decoration on a file, types in creation order (later ones draw on top, as in VS Code).
    func decorations(for url: URL) -> [ExtensionDecoration] {
        _ = decorationsRevision
        guard let byType = decorationItems[url.standardizedFileURL] else { return [] }
        let keys = byType.keys.sorted { $0.count != $1.count ? $0.count < $1.count : $0 < $1 }
        return keys.flatMap { key -> [ExtensionDecoration] in
            guard let style = decorationStyles[key], let items = byType[key] else { return [] }
            return items.map { ExtensionDecoration(style: style, item: $0) }
        }
    }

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
                    workspaceFolder: root, settings: self.hostSettings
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
        decorationStyles = [:]
        decorationItems = [:]
        decorationsRevision += 1
        nodeVersion = ""
        containers = []
        for controller in webviews.values { controller.teardown() }
        webviews = [:]
        panels = []
        activePanelID = nil
        trees = [:]
        terminalSessions = [:]
        resolving = []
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

    /// Debounced like the language servers: every edit sends the whole text to the Node process, which then tells
    /// every extension. Typing sends once, 150 ms after the last key; anything that asks the host about the text
    /// (save, format, hover, commands) sends first.
    func didChange(_ document: EditorDocument) {
        let key = uri(document)
        guard openDocuments[key] != nil else { return }
        changeTasks[key]?.task.cancel()
        let task = Task { [weak self, weak document] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, let document else { return }
            self.flushChange(document)
        }
        changeTasks[key] = PendingChange(task: task, document: document)
    }

    private func flushAllChanges() {
        for pending in Array(changeTasks.values) { if let document = pending.document { flushChange(document) } }
    }

    /// Sends a pending edit to the host right away.
    func flushChange(_ document: EditorDocument) {
        let key = uri(document)
        guard let pending = changeTasks[key] else { return }
        pending.task.cancel()
        changeTasks[key] = nil
        guard openDocuments[key] != nil else { return }
        let version = document.version, text = document.text
        openDocuments[key] = (document.language.rawValue, version, text)
        guard let client else { return }
        Task { await client.changeDocument(uri: key, version: version, text: text) }
    }

    func didSave(_ document: EditorDocument) {
        flushChange(document)
        let text = document.text
        guard let client else { return }
        Task { await client.saveDocument(uri: uri(document), text: text) }
    }

    func didClose(_ document: EditorDocument) {
        let key = uri(document)
        changeTasks.removeValue(forKey: key)?.task.cancel()
        openDocuments[key] = nil
        if decorationItems.removeValue(forKey: document.url.standardizedFileURL) != nil { decorationsRevision += 1 }
        guard let client else { return }
        Task { await client.closeDocument(uri: key) }
    }

    // MARK: - Features

    func run(_ command: String, arguments: [JSONValue] = []) {
        guard let client else { return }
        flushAllChanges()
        Task {
            do { _ = try await client.execute(command: command, arguments: arguments) } catch {
                let message = (error as? RPCError)?.message ?? String(describing: error)
                showToast?(Toast(title: "Extension command failed", message: message))
            }
        }
    }

    func hover(for document: EditorDocument, at position: TextPosition) async -> String? {
        guard let client else { return nil }
        flushChange(document)
        let parts = await client.hover(uri: uri(document), line: position.line, character: position.character)
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// Completions from extensions' providers, as LSP items (VS Code's item kinds are one lower than LSP's).
    /// Empty quickly when no extension registered a provider.
    func completions(for document: EditorDocument, at position: TextPosition) async -> [CompletionItem] {
        guard let client, state == .running else { return [] }
        flushChange(document)
        let target = uri(document)
        // A busy extension never holds up the suggestion list: whatever hasn't answered in time is left out.
        let entries: [ExtensionHostClient.CompletionEntry] = await withTaskGroup(of: [ExtensionHostClient.CompletionEntry]?.self) { group in
            group.addTask { await client.completions(uri: target, line: position.line, character: position.character) }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(600))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
        return entries.prefix(500).enumerated().compactMap { offset, entry in
            var json: [String: JSONValue] = [
                "label": .string(entry.label), "insertText": .string(entry.insertText),
                "insertTextFormat": .int(entry.isSnippet ? 2 : 1),
            ]
            if let kind = entry.kind { json["kind"] = .int(kind + 1) }
            if let detail = entry.detail { json["detail"] = .string(detail) }
            if let documentation = entry.documentation { json["documentation"] = .string(documentation) }
            if let sortText = entry.sortText { json["sortText"] = .string(sortText) }
            if let filterText = entry.filterText { json["filterText"] = .string(filterText) }
            return CompletionItem(json: .object(json), index: 100_000 + offset)
        }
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
            // A new host process knows nothing yet: give it the language servers' problems again.
            if new == .running { for (url, items) in serverDiagnostics { sendServerDiagnostics(url, items) } }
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
        case .notification(let method, let params):
            handleNotification(method, params)
        }
    }

    private func appendLog(channel: String, text: String) {
        let line = text.hasSuffix("\n") ? text : text + "\n"
        log.append("[\(channel)] \(line)")
        logFile.append("[\(channel)] \(line)")
        #if DEBUG
        Self.mirror("[\(channel)] \(line)")
        #endif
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
        case "editor/applyEdits":
            return .success(.bool(applyEditorEdits(params)))
        case "window/showOpenDialog":
            return .success(Self.openDialog(params))
        case "window/showSaveDialog":
            return .success(Self.saveDialog(params))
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

    // MARK: - Views, webviews, trees

    private func send(_ method: String, _ params: JSONValue) {
        guard let client else { return }
        Task { await client.send(method, params) }
    }

    func tree(for viewID: String) -> ExtensionTreeModel {
        if let existing = trees[viewID] { return existing }
        let model = ExtensionTreeModel(
            fetch: { [weak self] handle in
                guard let self, let client = self.client else { return [] }
                let reply = await client.call("tree/children", ["viewId": .string(viewID), "element": handle.map { .int($0) } ?? .null], timeout: .seconds(30))
                return (reply?["items"]?.array ?? []).compactMap { ExtensionTreeModel.Node(json: $0) }
            },
            invoke: { [weak self] handle in self?.send("tree/invoke", ["viewId": .string(viewID), "handle": .int(handle)]) }
        )
        trees[viewID] = model
        return model
    }

    func resolveView(_ viewType: String) async {
        guard let client, webviews["view:\(viewType)"] == nil, !resolving.contains(viewType) else { return }
        resolving.insert(viewType)
        defer { resolving.remove(viewType) }
        _ = await client.call("views/resolve", ["viewType": .string(viewType)], timeout: .seconds(60))
    }

    func setVisible(_ controller: WebviewController, _ visible: Bool) {
        send("webview/visible", ["id": .string(controller.id), "visible": .bool(visible)])
    }

    func showPanel(_ panel: WebviewController) { activePanelID = panel.id }

    func closePanel(_ panel: WebviewController) {
        send("webview/disposed", ["id": .string(panel.id)])
        remove(panel)
    }

    private func remove(_ controller: WebviewController) {
        controller.teardown()
        webviews[controller.id] = nil
        panels.removeAll { $0.id == controller.id }
        if activePanelID == controller.id { activePanelID = panels.last?.id }
    }

    private func handleNotification(_ method: String, _ params: JSONValue) {
        switch method {
        case "decorations/type":
            guard let key = params["key"]?.string else { return }
            decorationStyles[key] = DecorationStyle(json: params["style"])
            decorationsRevision += 1
        case "decorations/disposeType":
            guard let key = params["key"]?.string else { return }
            decorationStyles[key] = nil
            for url in decorationItems.keys { decorationItems[url]?[key] = nil }
            decorationsRevision += 1
        case "decorations/set":
            guard let key = params["key"]?.string, let text = params["uri"]?.string,
                  let url = URL(string: text)?.standardizedFileURL, url.isFileURL else { return }
            let items = (params["items"]?.array ?? []).compactMap(DecorationItem.init(json:))
            let old = decorationItems[url]?[key] ?? []
            guard items != old else { return }
            decorationItems[url, default: [:]][key] = items.isEmpty ? nil : items
            decorationsRevision += 1
        case "codeLens/changed":
            codeLensRevision += 1
        case "views/update":
            containers = (params["containers"]?.array ?? []).compactMap { HostViewContainer(json: $0) }
        case "webview/create":
            guard let id = params["id"]?.string else { return }
            let isPanel = params["kind"]?.string == "panel"
            let options = params["options"] ?? .null
            let roots = (options["roots"]?.array ?? []).compactMap(\.string).map { URL(fileURLWithPath: $0) }
            let controller = WebviewController(
                id: id, viewType: params["viewType"]?.string ?? "", isPanel: isPanel, title: params["title"]?.string ?? "Extension",
                scriptsEnabled: options["enableScripts"]?.bool ?? false, roots: roots
            )
            controller.onMessage = { [weak self] message in self?.send("webview/message", ["id": .string(id), "message": message]) }
            controller.onConsole = { [weak self] text in self?.appendLog(channel: "webview \(id)", text: text) }
            controller.onCommand = { [weak self] command, args in self?.run(command, arguments: args) }
            webviews[id] = controller
            if isPanel {
                panels.append(controller)
                activePanelID = id
            }
        case "webview/options":
            if let id = params["id"]?.string {
                let roots = (params["roots"]?.array ?? []).compactMap(\.string).map { URL(fileURLWithPath: $0) }
                webviews[id]?.update(scriptsEnabled: params["enableScripts"]?.bool ?? false, roots: roots)
            }
        case "webview/html":
            if let id = params["id"]?.string { webviews[id]?.setHTML(params["html"]?.string ?? "") }
        case "webview/postMessage":
            if let id = params["id"]?.string, let message = params["message"] { webviews[id]?.post(message) }
        case "webview/title":
            if let id = params["id"]?.string { webviews[id]?.title = params["title"]?.string ?? "" }
        case "webview/reveal":
            if let id = params["id"]?.string, let controller = webviews[id], controller.isPanel { activePanelID = id }
        case "webview/dispose":
            if let id = params["id"]?.string, let controller = webviews[id] { remove(controller) }
        case "tree/refresh":
            if let id = params["viewId"]?.string, let model = trees[id] { Task { await model.reload() } }
        case "editor/reveal":
            if let text = params["uri"]?.string, let url = URL(string: text), url.isFileURL {
                reveal?(url, params["line"]?.int ?? 0, params["character"]?.int ?? 0)
            }
        case "terminal/create": createTerminal(params)
        case "terminal/sendText":
            if let id = params["id"]?.string { terminalSessions[id]?.send(params["text"]?.string ?? "") }
        case "terminal/show":
            if let id = params["id"]?.string, let session = terminalSessions[id], let terminals {
                terminals.activate(session)
                terminals.isVisible = true
            }
        case "terminal/dispose":
            if let id = params["id"]?.string, let session = terminalSessions.removeValue(forKey: id) {
                session.onExit = nil
                terminals?.kill(session)
            }
        default:
            break
        }
    }

    private func createTerminal(_ params: JSONValue) {
        guard let terminals, let id = params["id"]?.string else { return }
        let wasVisible = terminals.isVisible
        let directory = params["cwd"]?.string.map { URL(fileURLWithPath: $0) } ?? root
        terminals.newTerminal(in: directory, title: params["name"]?.string)
        terminals.isVisible = wasVisible
        guard let session = terminals.sessions.last else { return }
        terminalSessions[id] = session
        let previous = session.onExit
        session.onExit = { [weak self] session in
            previous?(session)
            self?.terminalSessions[id] = nil
            self?.send("terminal/closed", ["id": .string(id)])
        }
    }

    // MARK: - Editor

    /// Tells extensions which file is focused and where its caret/selection is.
    func editorState(_ document: EditorDocument?) {
        guard let document else { send("editor/state", [:]); return }
        let span: TextSpan
        if document.hasEditor {
            let selection = document.editor.textView.selectedRange()
            span = document.editor.lineIndex.textSpan(of: selection)
        } else {
            span = TextSpan(start: document.cursor, end: document.cursor)
        }
        let anchor: JSONValue = ["line": .int(span.start.line), "character": .int(span.start.character)]
        let active: JSONValue = ["line": .int(span.end.line), "character": .int(span.end.character)]
        send("editor/state", ["uri": .string(uri(document)), "selections": [["anchor": anchor, "active": active]]])
    }

    /// Queries the extension host's `bridge/getContext` endpoint (returns nil if the host isn't running).
    func bridgeContext() async -> HostEditorContext? {
        guard let client, state == .running else { return nil }
        return await client.bridgeContext()
    }

    /// Queries the extension host's `vscode.languages.getDiagnostics` endpoint.
    func bridgeDiagnostics(for url: URL? = nil) async -> [URL: [Diagnostic]] {
        guard let client, state == .running else {
            if let url { return [url.standardizedFileURL: diagnostics(for: url)] }
            return allDiagnostics
        }
        let raw = await client.bridgeDiagnostics(uri: url?.standardizedFileURL.absoluteString)
        var result: [URL: [Diagnostic]] = [:]
        for (uriString, list) in raw {
            if let parsed = URL(string: uriString)?.standardizedFileURL {
                result[parsed] = list
            }
        }
        return result
    }

    /// Applies a `WorkspaceEdit` through `vscode.workspace.applyEdit` when the host is running,
    /// otherwise directly through the local `applyEdits` callback.
    @discardableResult
    func applyWorkspaceEdit(_ edit: WorkspaceEdit) async -> Bool {
        if let client, state == .running {
            return await client.applyWorkspaceEdit(edit)
        }
        guard let applyEdits else { return false }
        var allOK = true
        for url in edit.order {
            guard let edits = edit.changes[url], !edits.isEmpty else { continue }
            let mapped = edits.map { (range: $0.range, text: $0.newText) }
            allOK = applyEdits(url, mapped) && allOK
        }
        return allOK
    }

    private func applyEditorEdits(_ params: JSONValue) -> Bool {
        guard let text = params["uri"]?.string, let url = URL(string: text), url.isFileURL, let applyEdits else { return false }
        let edits: [(range: TextSpan, text: String)] = (params["edits"]?.array ?? []).compactMap { raw in
            guard let sl = raw["range"]?["start"]?["line"]?.int, let sc = raw["range"]?["start"]?["character"]?.int,
                  let el = raw["range"]?["end"]?["line"]?.int, let ec = raw["range"]?["end"]?["character"]?.int else { return nil }
            return (TextSpan(start: TextPosition(line: sl, character: sc), end: TextPosition(line: el, character: ec)), raw["text"]?.string ?? "")
        }
        return applyEdits(url, edits)
    }

    /// Keeps decorations on their text through an edit that added or removed lines, until the extension sends new ones.
    func shiftDecorations(_ url: URL, editLine: Int, removedLines: Int, addedLines: Int, atLineStart: Bool) {
        let url = url.standardizedFileURL
        guard addedLines != removedLines, let byType = decorationItems[url] else { return }
        decorationItems[url] = byType.mapValues { items in
            items.compactMap { $0.shifted(editLine: editLine, removedLines: removedLines, addedLines: addedLines, atLineStart: atLineStart) }
        }
        decorationsRevision += 1
    }

    // MARK: - Language server diagnostics

    /// Ulna's own language servers' problems, mirrored into `vscode.languages.getDiagnostics` (not published back).
    func languageServerDiagnostics(_ url: URL, _ items: [Diagnostic]) {
        let url = url.standardizedFileURL
        guard serverDiagnostics[url] ?? [] != items else { return }
        serverDiagnostics[url] = items.isEmpty ? nil : items
        sendServerDiagnostics(url, items)
    }

    private func sendServerDiagnostics(_ url: URL, _ items: [Diagnostic]) {
        guard let client, state == .running else { return }
        let list: [JSONValue] = items.prefix(1000).map { item in
            var json: [String: JSONValue] = [
                "range": item.range.json, "severity": .int(item.severity.rawValue), "message": .string(item.message),
            ]
            if let source = item.source { json["source"] = .string(source) }
            if let code = item.code { json["code"] = .string(code) }
            return .object(json)
        }
        Task { await client.send("diagnostics/languageServer", ["uri": .string(url.absoluteString), "diagnostics": .array(list)]) }
    }

    // MARK: - Code actions and lenses

    /// Extensions' quick fixes for a range (their own diagnostics there are matched up in the host).
    func codeActions(for document: EditorDocument, range: TextSpan) async -> [HostCodeAction] {
        guard let client, state == .running else { return [] }
        flushChange(document)
        let reply = await client.call("languages/provideCodeActions", ["uri": .string(uri(document)), "range": range.json], timeout: .seconds(5))
        return (reply?["actions"]?.array ?? []).compactMap(HostCodeAction.init(json:))
    }

    func runCodeAction(_ id: Int) {
        guard let client else { return }
        flushAllChanges()
        Task { _ = await client.call("languages/runCodeAction", ["id": .int(id)], timeout: .seconds(30)) }
    }

    func codeLenses(for document: EditorDocument) async -> [HostCodeLens] {
        guard let client, state == .running else { return [] }
        flushChange(document)
        let reply = await client.call("languages/provideCodeLenses", ["uri": .string(uri(document))], timeout: .seconds(5))
        return (reply?["lenses"]?.array ?? []).compactMap(HostCodeLens.init(json:))
    }

    func runCodeLens(_ id: Int) {
        guard let client else { return }
        flushAllChanges()
        Task { _ = await client.call("languages/runCodeLens", ["id": .int(id)], timeout: .seconds(30)) }
    }

    /// Asks formatter extensions. True when one returned edits.
    @discardableResult
    func format(_ document: EditorDocument) async -> Bool {
        guard let client else { return false }
        flushChange(document)
        let reply = await client.call("languages/provideFormatting", ["uri": .string(uri(document))], timeout: .seconds(30))
        let edits: [(range: TextSpan, text: String)] = (reply?["edits"]?.array ?? []).compactMap { raw in
            guard let sl = raw["range"]?["start"]?["line"]?.int, let sc = raw["range"]?["start"]?["character"]?.int,
                  let el = raw["range"]?["end"]?["line"]?.int, let ec = raw["range"]?["end"]?["character"]?.int else { return nil }
            return (TextSpan(start: TextPosition(line: sl, character: sc), end: TextPosition(line: el, character: ec)), raw["text"]?.string ?? "")
        }
        if edits.isEmpty { return false }
        return applyEdits?(document.url, edits) ?? false
    }

    // MARK: - Dialogs

    private static func openDialog(_ params: JSONValue) -> JSONValue {
        let panel = NSOpenPanel()
        panel.canChooseFiles = params["canSelectFiles"]?.bool ?? true
        panel.canChooseDirectories = params["canSelectFolders"]?.bool ?? false
        panel.allowsMultipleSelection = params["canSelectMany"]?.bool ?? false
        if let title = params["title"]?.string { panel.title = title }
        if let label = params["openLabel"]?.string { panel.prompt = label }
        if let path = params["defaultPath"]?.string { panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent() }
        guard panel.runModal() == .OK else { return .null }
        return .array(panel.urls.map { .string($0.path) })
    }

    private static func saveDialog(_ params: JSONValue) -> JSONValue {
        let panel = NSSavePanel()
        if let title = params["title"]?.string { panel.title = title }
        if let label = params["saveLabel"]?.string { panel.prompt = label }
        if let path = params["defaultPath"]?.string {
            panel.directoryURL = URL(fileURLWithPath: path).deletingLastPathComponent()
            panel.nameFieldStringValue = URL(fileURLWithPath: path).lastPathComponent
        }
        guard panel.runModal() == .OK, let url = panel.url else { return .null }
        return .string(url.path)
    }

    #if DEBUG
    private static func mirror(_ text: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Ulna/extension-host-live.log")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }
    #endif
}

private struct PendingChange {
    let task: Task<Void, Never>
    weak var document: EditorDocument?
}
