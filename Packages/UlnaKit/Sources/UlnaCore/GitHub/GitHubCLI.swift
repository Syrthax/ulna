import Foundation

public struct GitHubUser: Sendable, Equatable {
    public let login: String
    public let name: String?
    public let avatarURL: URL?
    public var displayName: String { (name?.isEmpty == false ? name : nil) ?? login }
    public var initials: String {
        let words = displayName.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).prefix(2)
        let letters = words.compactMap(\.first).map(String.init).joined().uppercased()
        return letters.isEmpty ? "?" : letters
    }
}

public struct GitHubRepository: Identifiable, Sendable, Hashable {
    public let fullName: String
    public let description: String?
    public let isPrivate: Bool
    public let isFork: Bool
    public let pushedAt: Date?
    public var id: String { fullName.lowercased() }
    public var name: String { String(fullName.split(separator: "/").last ?? "") }
    public var owner: String { String(fullName.split(separator: "/").first ?? "") }
}

public enum GitHubAccountState: Sendable, Equatable {
    /// The GitHub CLI isn't installed.
    case noCLI
    case signedOut
    case signedIn(GitHubUser)
}

/// Everything GitHub in Ulna goes through the `gh` command line tool and its login, so Ulna never stores a token.
public enum GitHubCLI {
    private static func environment() async -> [String: String] {
        var env = await ShellEnvironment.resolve()
        env["GH_PROMPT_DISABLED"] = "1"
        env["NO_COLOR"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        return env
    }

    public static func locate() async -> URL? {
        ShellEnvironment.which("gh", path: await environment()["PATH"] ?? "")
    }

    // MARK: - Account

    public static func state() async -> GitHubAccountState {
        guard let gh = await locate() else { return .noCLI }
        let result = await ProcessRunner.run(gh, arguments: ["api", "user"], directory: nil, environment: await environment(), timeout: 20)
        guard let result, result.succeeded, let user = parseUser(Data(result.output.utf8)) else { return .signedOut }
        return .signedIn(user)
    }

    static func parseUser(_ data: Data) -> GitHubUser? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let login = object["login"] as? String else { return nil }
        return GitHubUser(login: login, name: object["name"] as? String, avatarURL: (object["avatar_url"] as? String).flatMap(URL.init(string:)))
    }

    /// Logs the CLI out (this also signs the terminal's `gh` out, since they share one login).
    public static func signOut() async {
        guard let gh = await locate() else { return }
        _ = await ProcessRunner.run(
            gh, arguments: ["auth", "logout", "--hostname", "github.com"], directory: nil, environment: await environment(), timeout: 20
        )
    }

    // MARK: - Repositories

    public static func repositories() async -> Result<[GitHubRepository], ExtensionFailure> {
        guard let gh = await locate() else { return .failure(ExtensionFailure("Install the GitHub CLI (brew install gh).")) }
        let query = "user/repos?per_page=100&sort=pushed&affiliation=owner,collaborator,organization_member"
        let jq = ".[] | {n: .full_name, d: .description, p: .private, f: .fork, t: .pushed_at}"
        guard let result = await ProcessRunner.run(
            gh, arguments: ["api", query, "--paginate", "--jq", jq], directory: nil, environment: await environment(), timeout: 120
        ) else { return .failure(ExtensionFailure("Couldn’t run the GitHub CLI.")) }
        guard result.succeeded else {
            let text = result.error.isEmpty ? "GitHub didn’t answer." : result.error.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(ExtensionFailure(text))
        }
        return .success(parseRepositories(result.output))
    }

    /// One JSON object per line, as produced by the `--jq` filter above.
    static func parseRepositories(_ text: String) -> [GitHubRepository] {
        let formatter = ISO8601DateFormatter()
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let name = object["n"] as? String else { return nil }
            return GitHubRepository(
                fullName: name, description: object["d"] as? String, isPrivate: object["p"] as? Bool ?? false,
                isFork: object["f"] as? Bool ?? false, pushedAt: (object["t"] as? String).flatMap(formatter.date(from:))
            )
        }
    }

    // MARK: - Clone

    /// Clones `owner/name` into `parent/name`. Returns the new folder.
    public static func clone(_ repository: GitHubRepository, into parent: URL) async -> Result<URL, ExtensionFailure> {
        guard let gh = await locate() else { return .failure(ExtensionFailure("Install the GitHub CLI (brew install gh).")) }
        let target = parent.appendingPathComponent(repository.name)
        if FileManager.default.fileExists(atPath: target.path) {
            return .failure(ExtensionFailure("“\(repository.name)” already exists in \(parent.lastPathComponent). Choose another folder."))
        }
        guard let result = await ProcessRunner.run(
            gh, arguments: ["repo", "clone", repository.fullName, target.path], directory: parent, environment: await environment(), timeout: 1800
        ) else { return .failure(ExtensionFailure("Couldn’t run the GitHub CLI.")) }
        guard result.succeeded else {
            let text = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(ExtensionFailure(text.isEmpty ? "The clone failed." : text))
        }
        return .success(target)
    }

    // MARK: - Login

    /// `gh auth login` driven without a terminal: GitHub's device flow. The caller shows the code and opens the page.
    public final class Login: @unchecked Sendable {
        public enum Event: Sendable, Equatable {
            case code(String, url: URL)
            case finished(success: Bool, message: String)
        }

        public let events: AsyncStream<Event>
        private let continuation: AsyncStream<Event>.Continuation
        private var process: Process?
        private let lock = NSLock()
        private var buffer = ""
        private var sentCode = false

        public init() {
            (events, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        }

        public func start() async {
            guard let gh = await GitHubCLI.locate() else {
                continuation.yield(.finished(success: false, message: "Install the GitHub CLI first (brew install gh)."))
                continuation.finish()
                return
            }
            let process = Process()
            process.executableURL = gh
            process.arguments = ["auth", "login", "--hostname", "github.com", "--git-protocol", "https", "--web", "--skip-ssh-key"]
            process.environment = await GitHubCLI.environment()
            let output = Pipe()
            let input = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = input
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
                self?.receive(String(decoding: chunk, as: UTF8.self))
            }
            process.terminationHandler = { [weak self] finished in
                output.fileHandleForReading.readabilityHandler = nil
                self?.finish(status: finished.terminationStatus)
            }
            do {
                try process.run()
                lock.withLock { self.process = process }
                try? input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
            } catch {
                continuation.yield(.finished(success: false, message: error.localizedDescription))
                continuation.finish()
            }
        }

        public func cancel() {
            let running = lock.withLock { process }
            if running?.isRunning == true { running?.terminate() }
        }

        private func receive(_ text: String) {
            let code: String? = lock.withLock {
                buffer += text
                guard !sentCode, let range = buffer.range(of: #"[A-Z0-9]{4}-[A-Z0-9]{4}"#, options: .regularExpression) else { return nil }
                sentCode = true
                return String(buffer[range])
            }
            if let code, let url = URL(string: "https://github.com/login/device") { continuation.yield(.code(code, url: url)) }
        }

        private func finish(status: Int32) {
            let text = lock.withLock { buffer }.trimmingCharacters(in: .whitespacesAndNewlines)
            continuation.yield(.finished(success: status == 0, message: status == 0 ? "Signed in." : (text.isEmpty ? "Sign-in was cancelled." : text)))
            continuation.finish()
        }
    }
}
