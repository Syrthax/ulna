import Foundation
import UlnaCore

/// Where Ulna keeps language servers it installed itself, and the Node that runs them.
public struct ManagedServers: Sendable {
    public var root: URL
    public var node: URL
    public init(root: URL, node: URL) { self.root = root; self.node = node }
}

/// What to download so a language gets a server (an npm package set installed under Ulna's own folder).
public struct InstallRecipe: Sendable, Hashable {
    public var id: String
    public var name: String
    public var packages: [String]
    /// Rough download size, so the user knows what to expect.
    public var approxMegabytes: Int
}

/// Known language servers and how to find them. The first one found on the user's PATH wins, then ones Ulna installed.
public enum ServerRegistry {
    struct NPM {
        var installID: String
        var packages: [String]
        /// Name of the executable the package puts in `node_modules/.bin`.
        var binary: String
        var megabytes: Int
        /// A file under `node_modules` the server can't work without. Missing means a broken or incompatible
        /// install, which is then installed again.
        var requires: String?
    }

    struct Candidate {
        var id: String
        var name: String
        var languages: [String]
        var executable: String
        var arguments: [String]
        /// Also try `xcrun --find <executable>` (Xcode toolchain).
        var viaXcrun = false
        /// Set when Ulna can install it by itself.
        var npm: NPM?
        var hint: String?
    }

    private static let langservers = NPM(installID: "vscode-langservers", packages: ["vscode-langservers-extracted"],
                                         binary: "", megabytes: 12)

    private static func vscode(_ binary: String) -> NPM {
        var recipe = langservers
        recipe.binary = binary
        return recipe
    }

    static let candidates: [Candidate] = [
        Candidate(id: "sourcekit-lsp", name: "SourceKit-LSP", languages: ["swift"],
                  executable: "sourcekit-lsp", arguments: [], viaXcrun: true),
        Candidate(id: "clangd", name: "clangd", languages: ["c", "cpp", "objective-c", "objective-cpp"],
                  executable: "clangd", arguments: ["--background-index=false"], viaXcrun: true,
                  hint: "xcode-select --install"),
        Candidate(id: "rust-analyzer", name: "rust-analyzer", languages: ["rust"],
                  executable: "rust-analyzer", arguments: [], hint: "rustup component add rust-analyzer"),
        Candidate(id: "gopls", name: "gopls", languages: ["go"], executable: "gopls", arguments: [],
                  hint: "go install golang.org/x/tools/gopls@latest"),
        Candidate(id: "pyright", name: "Pyright", languages: ["python"],
                  executable: "pyright-langserver", arguments: ["--stdio"],
                  npm: NPM(installID: "pyright", packages: ["pyright"], binary: "pyright-langserver", megabytes: 15)),
        Candidate(id: "pylsp", name: "Python LSP", languages: ["python"], executable: "pylsp", arguments: []),
        Candidate(id: "typescript-language-server", name: "TypeScript",
                  languages: ["typescript", "typescriptreact", "javascript", "javascriptreact"],
                  executable: "typescript-language-server", arguments: ["--stdio"],
                  // TypeScript 7 (the native port) has no tsserver.js, which typescript-language-server needs.
                  npm: NPM(installID: "typescript", packages: ["typescript-language-server", "typescript@5"],
                           binary: "typescript-language-server", megabytes: 30, requires: "typescript/lib/tsserver.js")),
        // VS Code's own language servers, published as `vscode-langservers-extracted`.
        Candidate(id: "vscode-json", name: "JSON", languages: ["json", "jsonc"],
                  executable: "vscode-json-language-server", arguments: ["--stdio"],
                  npm: vscode("vscode-json-language-server")),
        Candidate(id: "vscode-css", name: "CSS", languages: ["css", "scss", "less"],
                  executable: "vscode-css-language-server", arguments: ["--stdio"],
                  npm: vscode("vscode-css-language-server")),
        Candidate(id: "vscode-html", name: "HTML", languages: ["html"],
                  executable: "vscode-html-language-server", arguments: ["--stdio"],
                  npm: vscode("vscode-html-language-server")),
        Candidate(id: "bash-language-server", name: "Bash", languages: ["shellscript"],
                  executable: "bash-language-server", arguments: ["start"],
                  npm: NPM(installID: "bash", packages: ["bash-language-server"], binary: "bash-language-server", megabytes: 8)),
        Candidate(id: "yaml-language-server", name: "YAML", languages: ["yaml"],
                  executable: "yaml-language-server", arguments: ["--stdio"],
                  npm: NPM(installID: "yaml", packages: ["yaml-language-server"], binary: "yaml-language-server", megabytes: 10)),
        Candidate(id: "dockerfile-language-server", name: "Dockerfile", languages: ["dockerfile"],
                  executable: "docker-langserver", arguments: ["--stdio"],
                  npm: NPM(installID: "dockerfile", packages: ["dockerfile-language-server-nodejs"],
                           binary: "docker-langserver", megabytes: 5)),
        Candidate(id: "intelephense", name: "PHP (Intelephense)", languages: ["php"],
                  executable: "intelephense", arguments: ["--stdio"],
                  npm: NPM(installID: "intelephense", packages: ["intelephense"], binary: "intelephense", megabytes: 8)),
        Candidate(id: "svelte-language-server", name: "Svelte", languages: ["svelte"],
                  executable: "svelteserver", arguments: ["--stdio"],
                  npm: NPM(installID: "svelte", packages: ["svelte-language-server", "typescript"],
                           binary: "svelteserver", megabytes: 35)),
        // Servers distributed outside npm: used when installed, with a hint when not.
        Candidate(id: "jdtls", name: "Eclipse JDT", languages: ["java"], executable: "jdtls", arguments: [],
                  hint: "brew install jdtls"),
        Candidate(id: "kotlin-language-server", name: "Kotlin", languages: ["kotlin"],
                  executable: "kotlin-language-server", arguments: [], hint: "brew install kotlin-language-server"),
        Candidate(id: "csharp-ls", name: "C# (csharp-ls)", languages: ["csharp"], executable: "csharp-ls",
                  arguments: [], hint: "dotnet tool install -g csharp-ls"),
        Candidate(id: "solargraph", name: "Solargraph", languages: ["ruby"], executable: "solargraph",
                  arguments: ["stdio"], hint: "gem install solargraph"),
        Candidate(id: "lua-language-server", name: "Lua", languages: ["lua"], executable: "lua-language-server",
                  arguments: [], hint: "brew install lua-language-server"),
        Candidate(id: "dart", name: "Dart", languages: ["dart"], executable: "dart",
                  arguments: ["language-server"], hint: "brew install dart-sdk"),
        Candidate(id: "zls", name: "ZLS", languages: ["zig"], executable: "zls", arguments: [], hint: "brew install zls"),
        Candidate(id: "haskell-language-server", name: "Haskell", languages: ["haskell"],
                  executable: "haskell-language-server-wrapper", arguments: ["--lsp"], hint: "ghcup install hls"),
        Candidate(id: "ocamllsp", name: "OCaml", languages: ["ocaml"], executable: "ocamllsp", arguments: [],
                  hint: "opam install ocaml-lsp-server"),
        Candidate(id: "elixir-ls", name: "ElixirLS", languages: ["elixir"], executable: "elixir-ls", arguments: [],
                  hint: "brew install elixir-ls"),
        Candidate(id: "clojure-lsp", name: "Clojure", languages: ["clojure"], executable: "clojure-lsp", arguments: [],
                  hint: "brew install clojure-lsp/brew/clojure-lsp-native"),
        Candidate(id: "terraform-ls", name: "Terraform", languages: ["terraform"], executable: "terraform-ls",
                  arguments: ["serve"], hint: "brew install hashicorp/tap/terraform-ls"),
        Candidate(id: "marksman", name: "Marksman", languages: ["markdown"], executable: "marksman",
                  arguments: ["server"], hint: "brew install marksman"),
        Candidate(id: "taplo", name: "Taplo", languages: ["toml"], executable: "taplo", arguments: ["lsp", "stdio"],
                  hint: "brew install taplo"),
        Candidate(id: "metals", name: "Metals", languages: ["scala"], executable: "metals", arguments: [],
                  hint: "brew install coursier/formulas/coursier && cs install metals"),
        Candidate(id: "cmake-language-server", name: "CMake", languages: ["cmake"],
                  executable: "cmake-language-server", arguments: [], hint: "pipx install cmake-language-server"),
        Candidate(id: "sql-language-server", name: "SQL", languages: ["sql"], executable: "sqls", arguments: [],
                  hint: "go install github.com/sqls-server/sqls@latest"),
    ]

    private static let managedLock = NSLock()
    nonisolated(unsafe) private static var managedValue: ManagedServers?

    /// Set once at launch: where installed servers live and which Node runs them.
    public static var managed: ManagedServers? {
        get { managedLock.withLock { managedValue } }
        set { managedLock.withLock { managedValue = newValue } }
    }

    /// The server to use for a language, or nil if none is installed.
    public static func config(for language: LanguageID, path: String) -> ServerConfig? {
        for candidate in candidates where candidate.languages.contains(language.rawValue) {
            let languages = Set(candidate.languages.map { LanguageID(rawValue: $0) })
            if let url = locate(candidate, path: path) {
                return ServerConfig(id: candidate.id, name: candidate.name, languages: languages,
                                    executable: url, arguments: candidate.arguments)
            }
            if let managed, let npm = candidate.npm {
                let bin = managed.root.appendingPathComponent("\(npm.installID)/node_modules/.bin/\(npm.binary)")
                let script = bin.resolvingSymlinksInPath()
                let modules = managed.root.appendingPathComponent("\(npm.installID)/node_modules")
                let complete = npm.requires.map { FileManager.default.fileExists(atPath: modules.appendingPathComponent($0).path) } ?? true
                if complete, FileManager.default.fileExists(atPath: script.path) {
                    return ServerConfig(id: candidate.id, name: candidate.name, languages: languages,
                                        executable: managed.node, arguments: [script.path] + candidate.arguments)
                }
            }
        }
        return nil
    }

    /// What Ulna can install for a language that has no server yet.
    public static func installRecipe(for language: LanguageID) -> InstallRecipe? {
        guard let candidate = candidates.first(where: { $0.languages.contains(language.rawValue) && $0.npm != nil }),
              let npm = candidate.npm else { return nil }
        return InstallRecipe(id: npm.installID, name: candidate.name, packages: npm.packages, approxMegabytes: npm.megabytes)
    }

    /// Install hints for the "no language server" status.
    public static func installHint(for language: LanguageID) -> String? {
        guard let candidate = candidates.first(where: { $0.languages.contains(language.rawValue) && ($0.hint != nil || $0.npm != nil) })
        else { return nil }
        return candidate.hint ?? candidate.npm.map { "npm i -g " + $0.packages.joined(separator: " ") }
    }

    private static func locate(_ candidate: Candidate, path: String) -> URL? {
        if let url = ShellEnvironment.which(candidate.executable, path: path) {
            // A rustup stub runs only if some toolchain has the component; otherwise it exits at once with
            // "Unknown binary", which would look like a crashing server instead of a missing one.
            if url.resolvingSymlinksInPath().lastPathComponent == "rustup", !rustupHas(candidate.executable, stub: url) { return nil }
            return url
        }
        guard candidate.viaXcrun else { return nil }
        return xcrunFind(candidate.executable)
    }

    /// Whether any rustup toolchain has `tool` (RUSTUP_HOME, else `~/.rustup` beside the stub's `.cargo`).
    static func rustupHas(_ tool: String, stub: URL) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let home = environment["RUSTUP_HOME"].map { URL(fileURLWithPath: $0) }
            ?? stub.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".rustup")
        let toolchains = home.appendingPathComponent("toolchains")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: toolchains.path)) ?? []
        return names.contains { FileManager.default.isExecutableFile(atPath: toolchains.appendingPathComponent("\($0)/bin/\(tool)").path) }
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

    /// Forget that a language had no server, after one was installed.
    public func retry(_ language: LanguageID) { missing.remove(language) }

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
