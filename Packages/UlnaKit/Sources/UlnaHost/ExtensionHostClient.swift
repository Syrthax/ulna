import Foundation
import UlnaCore
import UlnaLSP

public struct HostEditorContext: Sendable, Hashable {
    public struct ActiveFile: Sendable, Hashable {
        public var uri: String
        public var languageID: String
        public var version: Int
        public var text: String
        public var selection: TextSpan?
        public var selectedText: String
        public var diagnostics: [Diagnostic]
    }

    public var workspaceRoot: String?
    public var activeFile: ActiveFile?
    public var openFileURIs: [String]
}

public struct HostConfiguration: Sendable {
    public var nodeURL: URL
    public var scriptURL: URL
    public var extensionsRoot: URL
    public var dataRoot: URL
    public var workspaceFolder: URL?
    public var settings: [String: JSONValue]

    public init(nodeURL: URL, scriptURL: URL, extensionsRoot: URL, dataRoot: URL, workspaceFolder: URL?, settings: [String: JSONValue] = [:]) {
        self.nodeURL = nodeURL
        self.scriptURL = scriptURL
        self.extensionsRoot = extensionsRoot
        self.dataRoot = dataRoot
        self.workspaceFolder = workspaceFolder
        self.settings = settings
    }
}

public struct HostCommand: Sendable, Hashable, Identifiable {
    public var command: String
    public var title: String
    public var category: String?
    public var extensionID: String
    public var id: String { command }
}

public struct HostExtension: Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    public var version: String
    /// Absolute path of the extension's logo, if it ships one.
    public var iconPath: String?
}

public struct HostStatusItem: Sendable, Hashable, Identifiable {
    public var id: String
    public var text: String
    public var tooltip: String?
    public var command: String?
    public var isLeft: Bool
    public var priority: Int
}

public enum HostState: Sendable, Equatable {
    case stopped
    case starting
    case running
    /// Crashed; will be restarted after a pause.
    case restarting
    /// Gave up (too many crashes, or could not launch).
    case failed(String)
}

public enum ExtensionHostEvent: Sendable {
    case state(HostState)
    /// The host (re)started and loaded these extensions.
    case loaded(extensions: [HostExtension], commands: [HostCommand], nodeVersion: String)
    case extensionStatus(id: String, state: String, message: String?)
    case statusItem(HostStatusItem, visible: Bool)
    case statusItemRemoved(String)
    case diagnostics(uri: String, owner: String, items: [Diagnostic])
    case output(channel: String, text: String)
    case setting(key: String, value: JSONValue)
    /// Any other notification from the host (views, webviews, terminals, trees, editor commands).
    case notification(method: String, params: JSONValue)
}

/// Runs the Node extension host, supervises it, and exposes the app-facing API.
///
/// If the host dies it is restarted with backoff and every open document is replayed, so extensions see a
/// consistent workspace. After repeated crashes it stays down and reports `.failed`.
public actor ExtensionHostClient {
    public typealias RequestHandler = @Sendable (_ method: String, _ params: JSONValue?) async -> Result<JSONValue, RPCError>

    public nonisolated let events: AsyncStream<ExtensionHostEvent>
    private let continuation: AsyncStream<ExtensionHostEvent>.Continuation
    private let configuration: HostConfiguration
    private let requestHandler: RequestHandler

    private var transport: ProcessTransport?
    private var connection: JSONRPCConnection?
    private var policy = RestartPolicy()
    private var generation = 0
    private var stopped = false
    private var openDocuments: [String: DocumentState] = [:]
    private var settings: [String: JSONValue]
    /// The login-shell environment, resolved on first launch and reused by restarts. Launched from Finder the app's own
    /// PATH lacks Homebrew, cargo, go etc., so extensions (Go, Python, rust-analyzer, ESLint…) could not find their tools.
    private var environment: [String: String]?

    private struct DocumentState {
        var languageId: String
        var version: Int
        var text: String
    }

    public init(configuration: HostConfiguration, requestHandler: @escaping RequestHandler) {
        self.configuration = configuration
        self.requestHandler = requestHandler
        self.settings = configuration.settings
        (events, continuation) = AsyncStream.makeStream(of: ExtensionHostEvent.self, bufferingPolicy: .unbounded)
    }

    // MARK: - Lifecycle

    public func start() async {
        stopped = false
        await launch()
    }

    public func shutdown() async {
        stopped = true
        generation += 1
        if let connection {
            _ = try? await connection.request("shutdown", timeout: .seconds(5))
            await connection.close()
        }
        transport?.close()
        connection = nil
        transport = nil
        continuation.yield(.state(.stopped))
        continuation.finish()
    }

    private func launch() async {
        generation += 1
        let current = generation
        continuation.yield(.state(.starting))
        if environment == nil { environment = await ShellEnvironment.resolve() }
        guard current == generation, !stopped else { return }
        let transport = ProcessTransport(
            name: "extension-host", executable: configuration.nodeURL, arguments: [configuration.scriptURL.path],
            environment: environment ?? ProcessInfo.processInfo.environment, directory: configuration.workspaceFolder
        )
        do { try transport.start() } catch {
            continuation.yield(.state(.failed("Could not start Node.js: \(error)")))
            return
        }
        let connection = JSONRPCConnection(transport: transport, name: "extension-host")
        await connection.setHandlers(
            notification: { [weak self] method, params in await self?.handleNotification(method, params) },
            request: { [weak self] method, params in
                guard let self else { return .failure(.cancelled) }
                return await self.requestHandler(method, params)
            }
        )
        await connection.start()
        self.transport = transport
        self.connection = connection
        Task { [weak self] in
            for await exit in transport.exited { await self?.hostExited(exit, generation: current) }
        }
        do {
            let reply = try await connection.request("initialize", params: initializeParams(), timeout: .seconds(30))
            guard current == generation else { return }
            publishLoaded(reply)
            for (uri, document) in openDocuments { await sendOpen(uri: uri, document: document) }
            continuation.yield(.state(.running))
        } catch {
            guard current == generation else { return }
            Log.host.error("Extension host initialize failed: \(String(describing: error), privacy: .public)")
            transport.close()
        }
    }

    private func initializeParams() -> JSONValue {
        var params: [String: JSONValue] = [
            "extensionsRoot": .string(configuration.extensionsRoot.path),
            "dataRoot": .string(configuration.dataRoot.path),
            "settings": .object(settings),
        ]
        if let folder = configuration.workspaceFolder { params["workspaceFolder"] = .string(folder.path) }
        return .object(params)
    }

    private func publishLoaded(_ reply: JSONValue) {
        var extensions: [HostExtension] = []
        var commands: [HostCommand] = []
        for item in reply["extensions"]?.array ?? [] {
            guard let id = item["id"]?.string else { continue }
            extensions.append(HostExtension(id: id, displayName: item["displayName"]?.string ?? id, version: item["version"]?.string ?? "", iconPath: item["icon"]?.string))
            for command in item["commands"]?.array ?? [] {
                guard let name = command["command"]?.string else { continue }
                commands.append(HostCommand(
                    command: name, title: command["title"]?.string ?? name, category: command["category"]?.string, extensionID: id
                ))
            }
        }
        continuation.yield(.loaded(extensions: extensions, commands: commands, nodeVersion: reply["nodeVersion"]?.string ?? ""))
    }

    private func hostExited(_ exit: ProcessExit, generation exitedGeneration: Int) async {
        guard exitedGeneration == generation, !stopped, !exit.wasRequested else { return }
        Log.host.error("Extension host exited (status \(exit.status), signal \(exit.wasSignal))")
        await connection?.close()
        connection = nil
        transport = nil
        guard let delay = policy.recordCrash() else {
            continuation.yield(.state(.failed("The extension host keeps crashing, so extensions are turned off for this window.")))
            return
        }
        continuation.yield(.state(.restarting))
        try? await Task.sleep(for: .seconds(delay))
        guard !stopped, exitedGeneration == generation else { return }
        await launch()
    }

    /// The host's process id while it runs (for diagnostics and tests).
    public var processIdentifier: Int32? { transport?.processIdentifier }

    // MARK: - App -> host

    public func openDocument(uri: String, languageId: String, version: Int, text: String) async {
        let document = DocumentState(languageId: languageId, version: version, text: text)
        openDocuments[uri] = document
        await sendOpen(uri: uri, document: document)
    }

    public func changeDocument(uri: String, version: Int, text: String) {
        guard var document = openDocuments[uri] else { return }
        document.version = version
        document.text = text
        openDocuments[uri] = document
        connection?.notifyDetached("documents/change", ["uri": .string(uri), "version": .int(version), "text": .string(text)])
    }

    public func saveDocument(uri: String, text: String) {
        connection?.notifyDetached("documents/save", ["uri": .string(uri), "text": .string(text)])
    }

    public func closeDocument(uri: String) {
        openDocuments[uri] = nil
        connection?.notifyDetached("documents/close", ["uri": .string(uri)])
    }

    public func updateSettings(_ new: [String: JSONValue]) {
        settings = new
        connection?.notifyDetached("configuration/changed", ["settings": .object(new)])
    }

    /// Runs an extension command. Throws the host's error message if the command fails or does not exist.
    public func execute(command: String, arguments: [JSONValue] = []) async throws -> JSONValue {
        guard let connection else { throw RPCError(code: -1, message: "The extension host is not running.") }
        return try await connection.request("commands/execute", params: ["command": .string(command), "args": .array(arguments)], timeout: .seconds(120))
    }

    public func hover(uri: String, line: Int, character: Int) async -> [String] {
        guard let connection,
              let reply = try? await connection.request(
                "languages/provideHover", params: ["uri": .string(uri), "line": .int(line), "character": .int(character)], timeout: .seconds(5)
              ) else { return [] }
        return (reply["contents"]?.array ?? []).compactMap(\.string).filter { !$0.isEmpty }
    }

    public struct CompletionEntry: Sendable, Hashable {
        public var label: String
        public var detail: String?
        public var insertText: String
        public var isSnippet: Bool
        public var kind: Int?
        public var documentation: String?
        public var sortText: String?
        public var filterText: String?
    }

    public func completions(uri: String, line: Int, character: Int) async -> [CompletionEntry] {
        guard let connection,
              let reply = try? await connection.request(
                "languages/provideCompletion", params: ["uri": .string(uri), "line": .int(line), "character": .int(character)],
                timeout: .seconds(5)
              ) else { return [] }
        return (reply["items"]?.array ?? []).compactMap { item in
            guard let label = item["label"]?.string else { return nil }
            return CompletionEntry(
                label: label, detail: item["detail"]?.string, insertText: item["insertText"]?.string ?? label,
                isSnippet: item["isSnippet"]?.bool ?? false, kind: item["kind"]?.int,
                documentation: item["documentation"]?.string, sortText: item["sortText"]?.string,
                filterText: item["filterText"]?.string
            )
        }
    }

    private func sendOpen(uri: String, document: DocumentState) async {
        _ = try? await connection?.request("documents/open", params: [
            "uri": .string(uri), "languageId": .string(document.languageId), "version": .int(document.version), "text": .string(document.text),
        ], timeout: .seconds(30))
    }

    // MARK: - Host -> app

    private func handleNotification(_ method: String, _ params: JSONValue?) {
        let params = params ?? .null
        switch method {
        case "extension/status":
            guard let id = params["id"]?.string, let state = params["state"]?.string else { return }
            continuation.yield(.extensionStatus(id: id, state: state, message: params["message"]?.string))
        case "statusBar/update":
            guard let id = params["id"]?.string else { return }
            let item = HostStatusItem(
                id: id, text: params["text"]?.string ?? "", tooltip: params["tooltip"]?.string, command: params["command"]?.string,
                isLeft: (params["alignment"]?.int ?? 1) == 1, priority: params["priority"]?.int ?? 0
            )
            continuation.yield(.statusItem(item, visible: params["visible"]?.bool ?? false))
        case "statusBar/remove":
            if let id = params["id"]?.string { continuation.yield(.statusItemRemoved(id)) }
        case "diagnostics/publish":
            guard let uri = params["uri"]?.string else { return }
            let items: [Diagnostic] = (params["diagnostics"]?.array ?? []).compactMap { raw in
                // VS Code severities are 0...3; ours follow LSP (1...4).
                var adjusted = raw
                if var object = raw.object { object["severity"] = .int((raw["severity"]?.int ?? 0) + 1); adjusted = .object(object) }
                return Diagnostic(json: adjusted)
            }
            continuation.yield(.diagnostics(uri: uri, owner: params["owner"]?.string ?? "", items: items))
        case "output/append":
            continuation.yield(.output(channel: params["channel"]?.string ?? "Extension Host", text: params["text"]?.string ?? ""))
        case "configuration/update":
            if let key = params["key"]?.string, let value = params["value"] { continuation.yield(.setting(key: key, value: value)) }
        default:
            continuation.yield(.notification(method: method, params: params))
        }
    }

    // MARK: - Generic pass-through

    /// Fire-and-forget message to the host.
    public func send(_ method: String, _ params: JSONValue) {
        connection?.notifyDetached(method, params)
    }

    /// Request to the host; nil if it isn't running or the call failed.
    public func call(_ method: String, _ params: JSONValue, timeout: Duration = .seconds(30)) async -> JSONValue? {
        guard let connection else { return nil }
        return try? await connection.request(method, params: params, timeout: timeout)
    }

    /// Queries active editor content, selection range, and host diagnostics via the extension host bridge.
    public func bridgeContext() async -> HostEditorContext? {
        guard let reply = await call("bridge/getContext", [:], timeout: .seconds(5)) else { return nil }
        let active: HostEditorContext.ActiveFile? = if let raw = reply["activeFile"], !raw.isNull, let uri = raw["uri"]?.string {
            HostEditorContext.ActiveFile(
                uri: uri,
                languageID: raw["languageId"]?.string ?? "plaintext",
                version: raw["version"]?.int ?? 1,
                text: raw["text"]?.string ?? "",
                selection: TextSpan(json: raw["selection"]),
                selectedText: raw["selectedText"]?.string ?? "",
                diagnostics: (raw["diagnostics"]?.array ?? []).compactMap { Diagnostic(json: $0) }
            )
        } else {
            nil
        }
        let openURIs = (reply["openFiles"]?.array ?? []).compactMap { $0["uri"]?.string }
        return HostEditorContext(workspaceRoot: reply["workspaceRoot"]?.string, activeFile: active, openFileURIs: openURIs)
    }

    /// Queries host diagnostics for `uri` (or all files when nil) via `vscode.languages.getDiagnostics`.
    public func bridgeDiagnostics(uri: String? = nil) async -> [String: [Diagnostic]] {
        let params: JSONValue = uri.map { ["uri": .string($0)] } ?? [:]
        guard let reply = await call("bridge/getDiagnostics", params, timeout: .seconds(5)) else { return [:] }
        if let uri, let list = reply["diagnostics"]?.array {
            return [uri: list.compactMap { Diagnostic(json: $0) }]
        }
        var result: [String: [Diagnostic]] = [:]
        for entry in reply["entries"]?.array ?? [] {
            guard let fileURI = entry["uri"]?.string else { continue }
            result[fileURI] = (entry["diagnostics"]?.array ?? []).compactMap { Diagnostic(json: $0) }
        }
        return result
    }

    /// Routes a `WorkspaceEdit` through `vscode.workspace.applyEdit` inside the extension host.
    public func applyWorkspaceEdit(_ edit: WorkspaceEdit) async -> Bool {
        guard !edit.isEmpty else { return true }
        let changes: [JSONValue] = edit.order.compactMap { url in
            guard let edits = edit.changes[url], !edits.isEmpty else { return nil }
            let encoded = edits.map { item -> JSONValue in
                ["range": item.range.json, "newText": .string(item.newText)]
            }
            return ["uri": .string(url.absoluteString), "edits": .array(encoded)]
        }
        guard let reply = await call("bridge/applyWorkspaceEdit", ["changes": .array(changes)], timeout: .seconds(15)) else {
            return false
        }
        return reply["applied"]?.bool ?? false
    }
}

private extension JSONRPCConnection {
    /// Fire-and-forget from a nonisolated context.
    nonisolated func notifyDetached(_ method: String, _ params: JSONValue) {
        Task { await self.notify(method, params: params) }
    }
}
