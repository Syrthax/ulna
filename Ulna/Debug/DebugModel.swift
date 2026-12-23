import Foundation
import Observation
import UlnaCore
import UlnaLSP

/// One stack frame of the stopped thread.
struct DebugFrame: Identifiable, Hashable {
    let id: Int
    let name: String
    let url: URL?
    /// One-based, as the adapter reports it.
    let line: Int
    let column: Int
}

/// A variable or scope. `reference` > 0 means it has children, fetched on demand.
struct DebugVariable: Identifiable, Hashable {
    let id: String
    let name: String
    let value: String
    let type: String?
    let reference: Int
}

struct DebugConsoleLine: Identifiable, Hashable {
    enum Kind { case output, error, input, info }
    let id = UUID()
    let text: String
    let kind: Kind
}

/// Where the debuggee is paused, for the editor's highlight.
struct ExecutionPoint: Equatable {
    let url: URL
    /// Zero-based.
    let line: Int
}

/// A step-through debugging session over the Debug Adapter Protocol, plus the window's breakpoints.
///
/// The adapter runs in its own process (lldb-dap from Xcode, or debugpy): if it crashes, the session ends and
/// the app carries on. Every request is allowed to fail; failures end up as a line in the debug console.
@MainActor
@Observable
final class DebugModel {
    enum State: Equatable {
        case idle
        /// Installing the adapter (debugpy) on first use.
        case installing
        case building
        case starting
        case running
        case stopped(reason: String)

        var isActive: Bool { self != .idle }
        var isStopped: Bool { if case .stopped = self { true } else { false } }
    }

    private(set) var state = State.idle
    /// Zero-based breakpoint lines per file.
    private(set) var breakpoints: [URL: Set<Int>] = [:]
    /// Lines the adapter could not bind (no code there), drawn hollow.
    private(set) var unverified: [URL: Set<Int>] = [:]
    private(set) var frames: [DebugFrame] = []
    private(set) var selectedFrameID: Int?
    private(set) var scopes: [DebugVariable] = []
    private(set) var children: [Int: [DebugVariable]] = [:]
    private(set) var console: [DebugConsoleLine] = []
    private(set) var executionPoint: ExecutionPoint?
    private(set) var sessionName = ""

    /// Opens a file at a zero-based line (the workspace's `reveal`).
    @ObservationIgnored var reveal: ((URL, Int) -> Void)?
    /// The breakpoints or the execution point changed: redraw gutters.
    @ObservationIgnored var onDecorationsChange: (() -> Void)?

    @ObservationIgnored private var connection: DAPConnection?
    @ObservationIgnored private var transport: ProcessTransport?
    @ObservationIgnored private var stoppedThread: Int?
    @ObservationIgnored private var initialized: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var didInitialize = false
    @ObservationIgnored private var lastLaunch: (document: URL, language: LanguageID, root: URL?)?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// Bumped per session, so a late timer from an old session can't touch a new one.
    @ObservationIgnored private var generation = 0
    /// Canonical paths (as debug info records them) back to the URLs the editor uses.
    @ObservationIgnored private var aliases: [String: URL] = [:]
    private static let consoleLimit = 4000

    static let buildDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("UlnaDebug", isDirectory: true)
    static var debuggersDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Ulna/Debuggers", isDirectory: true)
    }

    static func canDebug(_ document: EditorDocument) -> Bool {
        DebugPlan.plan(for: document.url, language: document.language, buildDirectory: buildDirectory) != nil
    }

    // MARK: - Breakpoints

    func breakpointLines(for url: URL) -> Set<Int> { breakpoints[url.standardizedFileURL] ?? [] }
    func isUnverified(_ line: Int, in url: URL) -> Bool { unverified[url.standardizedFileURL]?.contains(line) == true }

    func toggleBreakpoint(_ url: URL, line: Int) {
        let url = url.standardizedFileURL
        var lines = breakpoints[url] ?? []
        if lines.contains(line) { lines.remove(line) } else { lines.insert(line) }
        breakpoints[url] = lines.isEmpty ? nil : lines
        onDecorationsChange?()
        syncBreakpoints(url)
    }

    func removeAllBreakpoints() {
        let files = Array(breakpoints.keys)
        breakpoints = [:]
        unverified = [:]
        onDecorationsChange?()
        for url in files { syncBreakpoints(url) }
    }

    /// The file's text changed: keep breakpoints on the same code. Sent to the adapter on the next save or start.
    func shift(_ url: URL, editLine: Int, removedLines: Int, addedLines: Int, atLineStart: Bool) {
        let url = url.standardizedFileURL
        guard let lines = breakpoints[url], !lines.isEmpty else { return }
        let moved = BreakpointShift.shift(lines, editLine: editLine, removedLines: removedLines, addedLines: addedLines,
                                          atLineStart: atLineStart)
        guard moved != lines else { return }
        breakpoints[url] = moved
        unverified[url] = nil
    }

    func setBreakpoints(_ saved: [URL: Set<Int>]) {
        breakpoints = saved.filter { !$0.value.isEmpty }
        onDecorationsChange?()
    }

    /// Saved files re-send their breakpoints, so a running session sees lines that moved.
    func fileSaved(_ url: URL) {
        if breakpoints[url.standardizedFileURL] != nil { syncBreakpoints(url.standardizedFileURL) }
    }

    private func syncBreakpoints(_ url: URL) {
        guard let connection, didInitialize else { return }
        let lines = (breakpoints[url] ?? []).sorted()
        let path = alias(url)
        Task { [weak self] in
            let body = try? await connection.request("setBreakpoints", arguments: [
                "source": ["path": .string(path), "name": .string(url.lastPathComponent)],
                "breakpoints": .array(lines.map { ["line": .int($0 + 1)] }),
            ])
            self?.recordVerification(url, lines: lines, body: body)
        }
    }

    private func alias(_ url: URL) -> String {
        let path = DebugPlan.canonicalPath(url)
        aliases[path] = url
        return path
    }

    private func editorURL(forAdapterPath path: String) -> URL {
        aliases[path] ?? URL(fileURLWithPath: path).standardizedFileURL
    }

    private func recordVerification(_ url: URL, lines: [Int], body: JSONValue?) {
        guard let results = body?["breakpoints"]?.array, results.count == lines.count else { return }
        var bad = Set<Int>()
        for (line, result) in zip(lines, results) where result["verified"]?.bool == false { bad.insert(line) }
        unverified[url] = bad.isEmpty ? nil : bad
        onDecorationsChange?()
    }

    // MARK: - Session

    func start(_ document: EditorDocument, root: URL?) {
        guard !state.isActive else { return }
        guard let plan = DebugPlan.plan(for: document.url, language: document.language, buildDirectory: Self.buildDirectory) else {
            log("Ulna can debug \(DebugPlan.supportedNames) files.", .error)
            return
        }
        lastLaunch = (document.url, document.language, root)
        console = []
        sessionName = "\(document.url.lastPathComponent) · \(plan.languageName)"
        startTask = Task { [weak self] in await self?.launch(plan, file: document.url, root: root) }
    }

    func restart() {
        guard let last = lastLaunch else { return }
        let plan = DebugPlan.plan(for: last.document, language: last.language, buildDirectory: Self.buildDirectory)
        Task { [weak self] in
            await self?.stopAndWait()
            guard let self, let plan else { return }
            self.console = []
            self.startTask = Task { [weak self] in await self?.launch(plan, file: last.document, root: last.root) }
        }
    }

    func stop() {
        Task { await stopAndWait() }
    }

    private func stopAndWait() async {
        startTask?.cancel()
        if let connection {
            _ = try? await connection.request("disconnect", arguments: ["terminateDebuggee": true], timeout: .seconds(2))
        }
        end(message: nil)
    }

    private func launch(_ plan: DebugPlan, file: URL, root: URL?) async {
        generation += 1
        didInitialize = false
        let environment = await ShellEnvironment.resolve()
        let path = environment["PATH"] ?? ShellEnvironment.augmentedPath("")
        let folder = file.deletingLastPathComponent()
        _ = alias(file)

        // 1. Build with debug info.
        if let build = plan.build, let tool = build.first {
            state = .building
            log("Building \(file.lastPathComponent)…", .info)
            try? FileManager.default.createDirectory(at: Self.buildDirectory, withIntermediateDirectories: true)
            guard let executable = ShellEnvironment.which(tool, path: path) else {
                fail("\(tool) isn’t installed. Install the Xcode Command Line Tools (xcode-select --install).")
                return
            }
            let result = await ProcessRunner.run(executable, arguments: Array(build.dropFirst()), directory: folder,
                                                 environment: environment, timeout: 300)
            guard !Task.isCancelled else { return }
            let output = ((result?.output ?? "") + (result?.error ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty { log(output, result?.succeeded == true ? .output : .error) }
            guard result?.succeeded == true else {
                fail("The build failed, so there is nothing to debug.")
                return
            }
        }

        // 2. Start the adapter.
        var launchArguments = plan.launch
        let adapter: (executable: URL, arguments: [String])
        switch plan.adapter {
        case .lldb:
            adapter = (URL(fileURLWithPath: "/usr/bin/xcrun"), ["lldb-dap"])
        case .debugpy:
            guard let python = ShellEnvironment.which("python3", path: path) else {
                fail("Python 3 isn’t installed. Install it with Homebrew: brew install python")
                return
            }
            guard let adapterPython = await installDebugpy(python: python, environment: environment) else { return }
            adapter = (adapterPython, ["-m", "debugpy.adapter"])
            if case .object(var object) = launchArguments {
                object["python"] = .string(python.path)
                launchArguments = .object(object)
            }
        }
        if case .object(var object) = launchArguments {
            object["env"] = .object(["PATH": .string(path)])
            launchArguments = .object(object)
        }
        guard !Task.isCancelled else { return }
        state = .starting
        let transport = ProcessTransport(name: "debug-adapter", executable: adapter.executable, arguments: adapter.arguments,
                                         environment: environment, directory: folder)
        do {
            try transport.start()
        } catch {
            fail("The debugger couldn’t start: \(error)")
            return
        }
        let connection = DAPConnection(transport: transport, name: "debug-adapter")
        self.transport = transport
        self.connection = connection
        await connection.setHandlers(
            event: { [weak self] event, body in await self?.handle(event: event, body: body) },
            reverseRequest: { command, _ in .failure(DAPError("Ulna doesn’t support \(command) yet.")) }
        )
        await connection.start()
        Task { [weak self] in
            for await exit in transport.exited where !exit.wasRequested {
                self?.end(message: "The debugger exited unexpectedly (status \(exit.status)).")
            }
        }

        // 3. initialize → launch → (initialized) → breakpoints → configurationDone.
        do {
            _ = try await connection.request("initialize", arguments: [
                "clientID": "ulna", "clientName": "Ulna", "adapterID": .string(plan.adapter.rawValue),
                "linesStartAt1": true, "columnsStartAt1": true, "pathFormat": "path",
                "supportsVariableType": true, "supportsRunInTerminalRequest": false, "locale": "en",
            ])
            // debugpy answers `launch` only after configurationDone, so don't wait for it here.
            let launch = Task { try await connection.request("launch", arguments: launchArguments, timeout: .seconds(60)) }
            await waitForInitialized()
            guard !Task.isCancelled, self.connection === connection else { return }
            for url in breakpoints.keys { syncBreakpoints(url) }
            _ = try? await connection.request("setExceptionBreakpoints", arguments: ["filters": []])
            _ = try await connection.request("configurationDone")
            _ = try await launch.value
            if state == .starting { state = .running }
        } catch {
            fail((error as? DAPError)?.message ?? error.localizedDescription)
        }
    }

    private func waitForInitialized() async {
        if didInitialize { return }
        await withCheckedContinuation { continuation in
            if didInitialize { continuation.resume(); return }
            initialized = continuation
            let session = generation
            Task { [weak self] in
                // An adapter that never sends `initialized` still gets configured.
                try? await Task.sleep(for: .seconds(10))
                guard let self, self.generation == session, self.initialized != nil else { return }
                self.markInitialized()
            }
        }
    }

    private func markInitialized() {
        didInitialize = true
        initialized?.resume()
        initialized = nil
    }

    /// debugpy lives in a private virtual environment, so it never touches the user's Python packages.
    private func installDebugpy(python: URL, environment: [String: String]) async -> URL? {
        let venv = Self.debuggersDirectory.appendingPathComponent("debugpy", isDirectory: true)
        let venvPython = venv.appendingPathComponent("bin/python3")
        if FileManager.default.isExecutableFile(atPath: venvPython.path),
           let check = await ProcessRunner.run(venvPython, arguments: ["-c", "import debugpy"], directory: nil,
                                               environment: environment, timeout: 20), check.succeeded {
            return venvPython
        }
        state = .installing
        log("Installing the Python debugger (debugpy) for Ulna…", .info)
        try? FileManager.default.createDirectory(at: Self.debuggersDirectory, withIntermediateDirectories: true)
        let create = await ProcessRunner.run(python, arguments: ["-m", "venv", "--clear", venv.path], directory: nil,
                                             environment: environment, timeout: 120)
        guard create?.succeeded == true else {
            fail("Couldn’t create a Python environment for the debugger. \(create?.error ?? "")")
            return nil
        }
        let install = await ProcessRunner.run(venvPython, arguments: ["-m", "pip", "install", "--quiet", "debugpy"],
                                              directory: nil, environment: environment, timeout: 300)
        guard install?.succeeded == true else {
            fail("Couldn’t install debugpy (are you online?). \(install?.error ?? "")")
            return nil
        }
        log("debugpy installed.", .info)
        return venvPython
    }

    private func fail(_ message: String) {
        log(message, .error)
        end(message: nil)
    }

    private func end(message: String?) {
        if let message { log(message, .error) }
        guard state.isActive || connection != nil else { return }
        let connection = connection
        self.connection = nil
        transport = nil
        if let connection { Task { await connection.close() } }
        state = .idle
        didInitialize = false
        initialized?.resume()
        initialized = nil
        stoppedThread = nil
        clearStopState()
        log("Debugging ended.", .info)
    }

    private func clearStopState() {
        frames = []
        scopes = []
        children = [:]
        selectedFrameID = nil
        if executionPoint != nil {
            executionPoint = nil
            onDecorationsChange?()
        }
    }

    // MARK: - Stepping

    func continueRunning() { threadRequest("continue") }
    func stepOver() { threadRequest("next") }
    func stepInto() { threadRequest("stepIn") }
    func stepOut() { threadRequest("stepOut") }

    func pause() {
        guard state == .running, let connection else { return }
        Task {
            let threads = try? await connection.request("threads")
            let id = threads?["threads"]?[0]?["id"]?.int ?? 1
            _ = try? await connection.request("pause", arguments: ["threadId": .int(id)])
        }
    }

    private func threadRequest(_ command: String) {
        guard state.isStopped, let connection, let thread = stoppedThread else { return }
        state = .running
        clearStopState()
        Task { [weak self] in
            do {
                _ = try await connection.request(command, arguments: ["threadId": .int(thread)])
            } catch {
                self?.log((error as? DAPError)?.message ?? "\(command) failed", .error)
            }
        }
    }

    // MARK: - Events

    private func handle(event: String, body: JSONValue?) {
        switch event {
        case "initialized":
            markInitialized()
        case "stopped":
            let reason = body?["reason"]?.string ?? "paused"
            stoppedThread = body?["threadId"]?.int ?? stoppedThread ?? 1
            state = .stopped(reason: reason)
            if reason == "exception", let text = body?["text"]?.string ?? body?["description"]?.string {
                log("Exception: \(text)", .error)
            }
            Task { await loadStack() }
        case "continued":
            if state.isStopped {
                state = .running
                clearStopState()
            }
        case "output":
            let category = body?["category"]?.string ?? "console"
            guard category != "telemetry", let text = body?["output"]?.string else { return }
            let trimmed = text.replacingOccurrences(of: "\r\n", with: "\n")
            log(trimmed.hasSuffix("\n") ? String(trimmed.dropLast()) : trimmed, category == "stderr" ? .error : .output)
        case "exited":
            if let code = body?["exitCode"]?.int { log("Program exited with code \(code).", .info) }
        case "terminated":
            end(message: nil)
        case "breakpoint":
            // Bound later (a library loaded): no longer hollow.
            guard body?["breakpoint"]?["verified"]?.bool == true, let path = body?["breakpoint"]?["source"]?["path"]?.string,
                  let line = body?["breakpoint"]?["line"]?.int else { return }
            let url = editorURL(forAdapterPath: path)
            if unverified[url]?.remove(line - 1) != nil {
                if unverified[url]?.isEmpty == true { unverified[url] = nil }
                onDecorationsChange?()
            }
        default:
            break
        }
    }

    private func loadStack() async {
        guard let connection, let thread = stoppedThread else { return }
        guard let body = try? await connection.request("stackTrace", arguments: ["threadId": .int(thread), "levels": 50]) else { return }
        frames = (body["stackFrames"]?.array ?? []).compactMap { frame in
            guard let id = frame["id"]?.int else { return nil }
            let path = frame["source"]?["path"]?.string
            return DebugFrame(
                id: id, name: frame["name"]?.string ?? "?",
                url: path.map { self.editorURL(forAdapterPath: $0) },
                line: frame["line"]?.int ?? 0, column: frame["column"]?.int ?? 0
            )
        }
        // The first frame with source the user can open: skip system library frames.
        if let first = frames.first(where: { $0.url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }) ?? frames.first {
            await select(first)
        }
    }

    func select(_ frame: DebugFrame) async {
        selectedFrameID = frame.id
        if let url = frame.url, FileManager.default.fileExists(atPath: url.path), frame.line > 0 {
            executionPoint = ExecutionPoint(url: url, line: frame.line - 1)
            reveal?(url, frame.line - 1)
        } else {
            executionPoint = nil
        }
        onDecorationsChange?()
        children = [:]
        guard let connection, let body = try? await connection.request("scopes", arguments: ["frameId": .int(frame.id)]) else {
            scopes = []
            return
        }
        scopes = (body["scopes"]?.array ?? []).enumerated().map { offset, scope in
            DebugVariable(id: "scope.\(offset)", name: scope["name"]?.string ?? "Scope", value: "", type: nil,
                          reference: scope["variablesReference"]?.int ?? 0)
        }
        // Locals open by default, like every debugger.
        if let first = scopes.first, first.reference > 0 { await loadChildren(first) }
    }

    func loadChildren(_ variable: DebugVariable) async {
        guard variable.reference > 0, children[variable.reference] == nil, let connection else { return }
        guard let body = try? await connection.request("variables", arguments: ["variablesReference": .int(variable.reference)])
        else { return }
        children[variable.reference] = (body["variables"]?.array ?? []).prefix(500).enumerated().map { offset, item in
            DebugVariable(
                id: "\(variable.id)/\(offset)", name: item["name"]?.string ?? "?",
                value: item["value"]?.string ?? "", type: item["type"]?.string,
                reference: item["variablesReference"]?.int ?? 0
            )
        }
    }

    /// Evaluates an expression in the selected frame (the debug console's input).
    func evaluate(_ expression: String) {
        let expression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty else { return }
        log(expression, .input)
        guard let connection else {
            log("Start debugging to evaluate expressions.", .error)
            return
        }
        var arguments: [String: JSONValue] = ["expression": .string(expression), "context": "repl"]
        if let frame = selectedFrameID { arguments["frameId"] = .int(frame) }
        Task { [weak self] in
            do {
                let body = try await connection.request("evaluate", arguments: .object(arguments))
                self?.log(body["result"]?.string ?? "", .output)
            } catch {
                self?.log((error as? DAPError)?.message ?? "Couldn’t evaluate that.", .error)
            }
        }
    }

    func clearConsole() { console = [] }

    private func log(_ text: String, _ kind: DebugConsoleLine.Kind) {
        // Programs and lldb end lines with \r\n; a lone \r would render as a hidden second line.
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for line in clean.split(separator: "\n", omittingEmptySubsequences: false).prefix(500) {
            console.append(DebugConsoleLine(text: String(line), kind: kind))
        }
        if console.count > Self.consoleLimit { console.removeFirst(console.count - Self.consoleLimit) }
    }
}
