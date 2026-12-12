import Foundation
import UlnaCore

/// How to launch a language server.
public struct ServerConfig: Sendable, Hashable {
    public var id: String
    public var name: String
    public var languages: Set<LanguageID>
    public var executable: URL
    public var arguments: [String]
    public var initializationOptions: JSONValue?

    public init(id: String, name: String, languages: Set<LanguageID>, executable: URL, arguments: [String] = [],
                initializationOptions: JSONValue? = nil) {
        self.id = id
        self.name = name
        self.languages = languages
        self.executable = executable
        self.arguments = arguments
        self.initializationOptions = initializationOptions
    }
}

public enum ServerState: Sendable, Equatable {
    case stopped
    case starting
    case running
    case restarting(attempt: Int)
    case failed(String)

    public var label: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting…"
        case .running: "Ready"
        case .restarting(let attempt): "Restarting (\(attempt))…"
        case .failed(let reason): "Stopped: \(reason)"
        }
    }
}

public enum LanguageServerEvent: Sendable {
    case state(ServerState)
    case diagnostics(URL, version: Int?, [Diagnostic])
    case message(String)
}

/// One supervised language-server process.
///
/// Every feature method returns an empty result on any failure, so a broken server degrades a feature
/// instead of breaking the editor. A crash triggers a backoff restart, and open documents are re-sent.
public actor LanguageServer {
    public nonisolated let config: ServerConfig
    public nonisolated let root: URL
    public nonisolated let events: AsyncStream<LanguageServerEvent>

    private struct OpenDocument {
        var languageID: LanguageID
        var version: Int
        var text: String
    }

    private let eventContinuation: AsyncStream<LanguageServerEvent>.Continuation
    private let environment: [String: String]
    private var transport: ProcessTransport?
    private var connection: JSONRPCConnection?
    private var capabilities: JSONValue = .null
    public private(set) var state: ServerState = .stopped
    private var policy = RestartPolicy()
    private var documents: [URL: OpenDocument] = [:]
    private var generation = 0
    private var stopRequested = false

    public init(config: ServerConfig, root: URL, environment: [String: String]) {
        self.config = config
        self.root = root
        self.environment = environment
        (events, eventContinuation) = AsyncStream.makeStream(of: LanguageServerEvent.self)
    }

    public var processIdentifier: Int32? { transport?.processIdentifier }

    // MARK: - Lifecycle

    public func start() async {
        stopRequested = false
        generation += 1
        let currentGeneration = generation
        setState(.starting)

        let transport = ProcessTransport(
            name: config.name, executable: config.executable, arguments: config.arguments,
            environment: environment, directory: root
        )
        do {
            try transport.start()
        } catch {
            Log.lsp.error("\(self.config.name, privacy: .public) failed to launch: \(String(describing: error), privacy: .public)")
            setState(.failed("couldn’t launch \(config.executable.lastPathComponent)"))
            return
        }
        let connection = JSONRPCConnection(transport: transport, name: config.name)
        await connection.setHandlers(
            notification: { [weak self] method, params in await self?.handleNotification(method, params) },
            request: { [weak self] method, params in
                await self?.handleRequest(method, params) ?? .failure(.methodNotFound(method))
            }
        )
        await connection.start()
        self.transport = transport
        self.connection = connection

        Task { [weak self] in
            for await exit in transport.exited {
                await self?.processExited(exit, generation: currentGeneration)
            }
        }

        do {
            let result = try await connection.request("initialize", params: initializeParams(), timeout: .seconds(60))
            guard currentGeneration == generation else { return }
            capabilities = result["capabilities"] ?? .null
            await connection.notify("initialized", params: .object([:]))
            setState(.running)
            for (url, document) in documents { await sendDidOpen(url, document) }
        } catch {
            guard currentGeneration == generation else { return }
            Log.lsp.error("\(self.config.name, privacy: .public) initialize failed: \(String(describing: error), privacy: .public)")
            setState(.failed("didn’t start"))
            stopRequested = true
            transport.close()
        }
    }

    /// Polite shutdown (`shutdown` + `exit`), then terminate.
    public func stop() async {
        stopRequested = true
        if let connection, state == .running {
            _ = try? await connection.request("shutdown", timeout: .seconds(3))
            await connection.notify("exit")
        }
        transport?.close()
        await connection?.close()
        transport = nil
        connection = nil
        setState(.stopped)
    }

    private func processExited(_ exit: ProcessExit, generation exitedGeneration: Int) async {
        guard exitedGeneration == generation else { return }
        await connection?.close()
        connection = nil
        transport = nil
        if stopRequested || exit.wasRequested {
            if case .failed = state { return }
            setState(.stopped)
            return
        }
        Log.lsp.error("\(self.config.name, privacy: .public) exited unexpectedly (status \(exit.status))")
        guard let delay = policy.recordCrash() else {
            setState(.failed("crashed \(policy.recentCrashCount) times"))
            return
        }
        setState(.restarting(attempt: policy.recentCrashCount))
        try? await Task.sleep(for: .seconds(delay))
        guard exitedGeneration == generation, !stopRequested else { return }
        await start()
    }

    private func setState(_ newState: ServerState) {
        guard state != newState else { return }
        state = newState
        eventContinuation.yield(.state(newState))
    }

    // MARK: - Documents

    public func open(_ url: URL, languageID: LanguageID, version: Int, text: String) async {
        let document = OpenDocument(languageID: languageID, version: version, text: text)
        documents[url] = document
        if state == .running { await sendDidOpen(url, document) }
    }

    /// Sends the full new text. Always valid for any server sync kind, and immune to range drift.
    public func change(_ url: URL, version: Int, text: String) async {
        guard var document = documents[url], version > document.version else { return }
        document.version = version
        document.text = text
        documents[url] = document
        guard state == .running, syncKind != 0 else { return }
        await connection?.notify("textDocument/didChange", params: [
            "textDocument": ["uri": .string(url.absoluteString), "version": .int(version)],
            "contentChanges": [["text": .string(text)]],
        ])
    }

    public func didSave(_ url: URL) async {
        guard state == .running, documents[url] != nil else { return }
        await connection?.notify("textDocument/didSave", params: ["textDocument": ["uri": .string(url.absoluteString)]])
    }

    public func close(_ url: URL) async {
        guard documents.removeValue(forKey: url) != nil, state == .running else { return }
        await connection?.notify("textDocument/didClose", params: ["textDocument": ["uri": .string(url.absoluteString)]])
    }

    private func sendDidOpen(_ url: URL, _ document: OpenDocument) async {
        await connection?.notify("textDocument/didOpen", params: [
            "textDocument": [
                "uri": .string(url.absoluteString),
                "languageId": .string(document.languageID.rawValue),
                "version": .int(document.version),
                "text": .string(document.text),
            ],
        ])
    }

    /// `TextDocumentSyncKind` (0 none, 1 full, 2 incremental).
    private var syncKind: Int {
        capabilities["textDocumentSync"]?.int ?? capabilities["textDocumentSync"]?["change"]?.int ?? 1
    }

    // MARK: - Features

    public var completionTriggerCharacters: Set<String> {
        Set(capabilities["completionProvider"]?["triggerCharacters"]?.array?.compactMap(\.string) ?? [])
    }

    public func completion(_ url: URL, at position: TextPosition, triggerCharacter: String?) async
        -> (items: [CompletionItem], isIncomplete: Bool) {
        var context: JSONValue = ["triggerKind": 1]
        if let triggerCharacter { context = ["triggerKind": 2, "triggerCharacter": .string(triggerCharacter)] }
        guard let result = await request("textDocument/completion", [
            "textDocument": ["uri": .string(url.absoluteString)], "position": position.json, "context": context,
        ], timeout: .seconds(5)) else { return ([], false) }
        return CompletionItem.list(from: result)
    }

    public func resolve(_ item: CompletionItem) async -> CompletionItem {
        guard capabilities["completionProvider"]?["resolveProvider"]?.bool == true,
              let result = await request("completionItem/resolve", item.raw, timeout: .seconds(2)),
              let resolved = CompletionItem(json: result, index: item.id, defaultCommitCharacters: item.commitCharacters)
        else { return item }
        return resolved
    }

    public func hover(_ url: URL, at position: TextPosition) async -> String? {
        guard let result = await request("textDocument/hover", [
            "textDocument": ["uri": .string(url.absoluteString)], "position": position.json,
        ], timeout: .seconds(5)) else { return nil }
        return Markup.markdown(from: result["contents"])
    }

    public func definition(_ url: URL, at position: TextPosition) async -> [Location] {
        guard let result = await request("textDocument/definition", [
            "textDocument": ["uri": .string(url.absoluteString)], "position": position.json,
        ], timeout: .seconds(10)) else { return [] }
        return Location.list(from: result)
    }

    private func request(_ method: String, _ params: JSONValue, timeout: Duration) async -> JSONValue? {
        guard state == .running, let connection else { return nil }
        do {
            return try await connection.request(method, params: params, timeout: timeout)
        } catch let error as RPCError where error.code == RPCError.requestCancelledCode {
            return nil
        } catch {
            let reason = String(describing: error)
            Log.lsp.debug("\(self.config.name, privacy: .public) \(method, privacy: .public): \(reason, privacy: .public)")
            return nil
        }
    }

    // MARK: - Server → client

    private func handleNotification(_ method: String, _ params: JSONValue?) {
        switch method {
        case "textDocument/publishDiagnostics":
            guard let uriString = params?["uri"]?.string, let url = URL(string: uriString) else { return }
            let diagnostics = params?["diagnostics"]?.array?.compactMap(Diagnostic.init(json:)) ?? []
            eventContinuation.yield(.diagnostics(url.standardizedFileURL, version: params?["version"]?.int, diagnostics))
        case "window/showMessage":
            if let message = params?["message"]?.string, (params?["type"]?.int ?? 4) <= 2 {
                eventContinuation.yield(.message("\(config.name): \(message)"))
            }
        case "window/logMessage":
            if let message = params?["message"]?.string {
                Log.lsp.debug("[\(self.config.name, privacy: .public)] \(message.prefix(500), privacy: .public)")
            }
        default:
            break
        }
    }

    private func handleRequest(_ method: String, _ params: JSONValue?) -> Result<JSONValue, RPCError> {
        switch method {
        case "workspace/configuration":
            let count = params?["items"]?.array?.count ?? 0
            return .success(.array(Array(repeating: .null, count: count)))
        case "client/registerCapability", "client/unregisterCapability", "window/workDoneProgress/create",
             "window/showMessageRequest", "workspace/codeLens/refresh", "workspace/semanticTokens/refresh",
             "workspace/inlayHint/refresh", "workspace/diagnostic/refresh":
            return .success(.null)
        case "workspace/workspaceFolders":
            return .success([["uri": .string(root.absoluteString), "name": .string(root.lastPathComponent)]])
        case "workspace/applyEdit":
            return .success(["applied": false, "failureReason": "Not supported yet"])
        default:
            return .failure(.methodNotFound(method))
        }
    }

    private func initializeParams() -> JSONValue {
        var params: JSONValue = [
            "processId": .int(Int(ProcessInfo.processInfo.processIdentifier)),
            "clientInfo": ["name": "Ulna", "version": "0.1.0"],
            "locale": "en",
            "rootUri": .string(root.absoluteString),
            "rootPath": .string(root.path),
            "workspaceFolders": [["uri": .string(root.absoluteString), "name": .string(root.lastPathComponent)]],
            "capabilities": [
                "general": ["positionEncodings": ["utf-16"]],
                "workspace": ["configuration": true, "workspaceFolders": true, "applyEdit": false],
                "window": ["workDoneProgress": false, "showMessage": [:]],
                "textDocument": [
                    "synchronization": ["didSave": true, "dynamicRegistration": false],
                    "completion": [
                        "contextSupport": true,
                        "completionItem": [
                            "snippetSupport": true,
                            "commitCharactersSupport": true,
                            "documentationFormat": ["markdown", "plaintext"],
                            "insertReplaceSupport": true,
                            "labelDetailsSupport": true,
                            "preselectSupport": true,
                            "resolveSupport": ["properties": ["documentation", "detail", "additionalTextEdits"]],
                        ],
                        "completionList": ["itemDefaults": ["commitCharacters"]],
                    ],
                    "hover": ["contentFormat": ["markdown", "plaintext"]],
                    "definition": ["linkSupport": true],
                    "publishDiagnostics": ["versionSupport": true],
                ],
            ],
        ]
        if let options = config.initializationOptions, case .object(var object) = params {
            object["initializationOptions"] = options
            params = .object(object)
        }
        return params
    }
}
