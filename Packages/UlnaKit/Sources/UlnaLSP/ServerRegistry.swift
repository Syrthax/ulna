import Foundation
import UlnaCore

/// Known language servers and how to find them. The first one found on the user's PATH wins.
public enum ServerRegistry {
    struct Candidate {
        var id: String
        var name: String
        var languages: [String]
        var executable: String
        var arguments: [String]
        /// Also try `xcrun --find <executable>` (Xcode toolchain).
        var viaXcrun = false
    }

    static let candidates: [Candidate] = [
        Candidate(id: "sourcekit-lsp", name: "SourceKit-LSP", languages: ["swift"],
                  executable: "sourcekit-lsp", arguments: [], viaXcrun: true),
        Candidate(id: "clangd", name: "clangd", languages: ["c", "cpp", "objective-c", "objective-cpp"],
                  executable: "clangd", arguments: ["--background-index=false"], viaXcrun: true),
        Candidate(id: "rust-analyzer", name: "rust-analyzer", languages: ["rust"],
                  executable: "rust-analyzer", arguments: []),
        Candidate(id: "gopls", name: "gopls", languages: ["go"], executable: "gopls", arguments: []),
        Candidate(id: "pyright", name: "Pyright", languages: ["python"],
                  executable: "pyright-langserver", arguments: ["--stdio"]),
        Candidate(id: "pylsp", name: "Python LSP", languages: ["python"], executable: "pylsp", arguments: []),
        Candidate(id: "typescript-language-server", name: "TypeScript",
                  languages: ["typescript", "typescriptreact", "javascript", "javascriptreact"],
                  executable: "typescript-language-server", arguments: ["--stdio"]),
        // VS Code's own language servers, published as `vscode-langservers-extracted`.
        Candidate(id: "vscode-json", name: "JSON", languages: ["json", "jsonc"],
                  executable: "vscode-json-language-server", arguments: ["--stdio"]),
        Candidate(id: "vscode-css", name: "CSS", languages: ["css", "scss", "less"],
                  executable: "vscode-css-language-server", arguments: ["--stdio"]),
        Candidate(id: "vscode-html", name: "HTML", languages: ["html"],
                  executable: "vscode-html-language-server", arguments: ["--stdio"]),
    ]

    /// The server to use for a language, or nil if none is installed.
    public static func config(for language: LanguageID, path: String) -> ServerConfig? {
        for candidate in candidates where candidate.languages.contains(language.rawValue) {
            if let url = locate(candidate, path: path) {
                return ServerConfig(
                    id: candidate.id, name: candidate.name, languages: Set(candidate.languages.map { LanguageID(rawValue: $0) }),
                    executable: url, arguments: candidate.arguments
                )
            }
        }
        return nil
    }

    /// Install hints for the "no language server" status.
    public static func installHint(for language: LanguageID) -> String? {
        switch language.rawValue {
        case "typescript", "typescriptreact", "javascript", "javascriptreact":
            "npm i -g typescript typescript-language-server"
        case "python": "npm i -g pyright"
        case "go": "go install golang.org/x/tools/gopls@latest"
        case "rust": "rustup component add rust-analyzer"
        case "json", "jsonc", "css", "scss", "less", "html": "npm i -g vscode-langservers-extracted"
        default: nil
        }
    }

    private static func locate(_ candidate: Candidate, path: String) -> URL? {
        if let url = ShellEnvironment.which(candidate.executable, path: path) { return url }
        guard candidate.viaXcrun else { return nil }
        return xcrunFind(candidate.executable)
    }

    private static let xcrunCache = XcrunCache()

    private static func xcrunFind(_ tool: String) -> URL? {
        if let cached = xcrunCache.get(tool) { return cached }
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", tool]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        let path = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, !path.isEmpty,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)
        xcrunCache.set(tool, url)
        return url
    }
}

private final class XcrunCache: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: URL] = [:]
    func get(_ key: String) -> URL? { lock.withLock { values[key] } }
    func set(_ key: String, _ value: URL) { lock.withLock { values[key] = value } }
}

/// Owns the language servers for one workspace root, started lazily per language.
public actor LanguageServerManager {
    public nonisolated let root: URL
    public nonisolated let events: AsyncStream<(server: ServerConfig, event: LanguageServerEvent)>
    private let eventContinuation: AsyncStream<(server: ServerConfig, event: LanguageServerEvent)>.Continuation
    private var environment: [String: String]?
    private var servers: [String: LanguageServer] = [:]
    private var missing: Set<LanguageID> = []

    public init(root: URL) {
        self.root = root
        (events, eventContinuation) = AsyncStream.makeStream()
    }

    /// The running (or starting) server for a language, launching it on first use.
    public func server(for language: LanguageID) async -> LanguageServer? {
        if missing.contains(language) { return nil }
        if let existing = servers.values.first(where: { $0.config.languages.contains(language) }) { return existing }
        let environment = await resolvedEnvironment()
        guard let config = ServerRegistry.config(for: language, path: environment["PATH"] ?? "") else {
            missing.insert(language)
            return nil
        }
        if let existing = servers[config.id] { return existing }
        let server = LanguageServer(config: config, root: root, environment: environment)
        servers[config.id] = server
        let continuation = eventContinuation
        Task {
            for await event in server.events { continuation.yield((config, event)) }
        }
        await server.start()
        return server
    }

    public func allServers() -> [LanguageServer] { Array(servers.values) }

    public func shutdown() async {
        await withTaskGroup(of: Void.self) { group in
            for server in servers.values { group.addTask { await server.stop() } }
        }
        servers.removeAll()
    }

    private func resolvedEnvironment() async -> [String: String] {
        if let environment { return environment }
        let resolved = await ShellEnvironment.resolve()
        environment = resolved
        return resolved
    }
}
