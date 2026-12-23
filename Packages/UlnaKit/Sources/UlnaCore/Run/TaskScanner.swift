import Foundation

/// A command the project defines: an npm script, a make target, `cargo test`, a VS Code task…
public struct ProjectTask: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable { case vscode = "tasks.json", npm, make, cargo, swift, go }
    public var name: String
    public var command: String
    public var source: Source
    /// Builds the project (⇧⌘B picks the first of these).
    public var isBuild: Bool
    public var id: String { "\(source.rawValue):\(name)" }

    public init(name: String, command: String, source: Source, isBuild: Bool = false) {
        self.name = name
        self.command = command
        self.source = source
        self.isBuild = isBuild
    }
}

/// Finds the tasks a folder defines, VS Code `tasks.json` first. Reads small files only; never runs anything.
public enum TaskScanner {
    public static func tasks(in root: URL) -> [ProjectTask] {
        var found: [ProjectTask] = []
        let fileManager = FileManager.default
        func read(_ name: String) -> String? {
            let url = root.appendingPathComponent(name)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000 else { return nil }
            return try? String(contentsOf: url, encoding: .utf8)
        }
        if let text = read(".vscode/tasks.json") { found += vscodeTasks(text) }
        if let text = read("package.json") {
            let runner = ["bun.lockb": "bun", "bun.lock": "bun", "pnpm-lock.yaml": "pnpm", "yarn.lock": "yarn"]
                .first { fileManager.fileExists(atPath: root.appendingPathComponent($0.key).path) }?.value ?? "npm"
            found += npmScripts(text, runner: runner)
        }
        if let text = read("Makefile") ?? read("makefile") ?? read("GNUmakefile") { found += makeTargets(text) }
        if fileManager.fileExists(atPath: root.appendingPathComponent("Cargo.toml").path) {
            found += [("build", true), ("run", false), ("test", false), ("check", false), ("clippy", false)].map {
                ProjectTask(name: "cargo \($0.0)", command: "cargo \($0.0)", source: .cargo, isBuild: $0.1)
            }
        }
        if fileManager.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            found += [("build", true), ("run", false), ("test", false)].map {
                ProjectTask(name: "swift \($0.0)", command: "swift \($0.0)", source: .swift, isBuild: $0.1)
            }
        }
        if fileManager.fileExists(atPath: root.appendingPathComponent("go.mod").path) {
            found += [
                ProjectTask(name: "go build", command: "go build ./...", source: .go, isBuild: true),
                ProjectTask(name: "go test", command: "go test ./...", source: .go),
                ProjectTask(name: "go run", command: "go run .", source: .go),
            ]
        }
        return found
    }

    /// The task ⇧⌘B runs: VS Code's default build task, else the first build-like one.
    public static func buildTask(in tasks: [ProjectTask]) -> ProjectTask? {
        tasks.first { $0.isBuild }
    }

    // MARK: - Parsers

    static func npmScripts(_ text: String, runner: String) -> [ProjectTask] {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = object["scripts"] as? [String: Any] else { return [] }
        let verb = runner == "npm" ? "npm run" : runner
        // Keep package.json's order where possible: JSONSerialization loses it, so order by position in the text.
        let names = scripts.keys.sorted { (text.range(of: "\"\($0)\"")?.lowerBound ?? text.endIndex) < (text.range(of: "\"\($1)\"")?.lowerBound ?? text.endIndex) }
        return names.map { name in
            ProjectTask(name: "\(runner) \(name)", command: "\(verb) \(RunPlanner.quoteIfNeeded(name))", source: .npm,
                        isBuild: name == "build")
        }
    }

    static func makeTargets(_ text: String) -> [ProjectTask] {
        var targets: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let first = line.first, first != "\t", first != " ", first != "#", first != "." else { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let after = line[line.index(after: colon)...]
            // `x := y` and `x ::= y` are variables, not rules.
            if after.hasPrefix("=") || after.hasPrefix(":=") { continue }
            for name in line[..<colon].split(separator: " ") {
                let target = String(name)
                guard !target.contains("%"), !target.contains("$"), !target.contains("="), !targets.contains(target) else { continue }
                targets.append(target)
            }
        }
        return targets.prefix(100).map { target in
            ProjectTask(name: "make \(target)", command: "make \(RunPlanner.quoteIfNeeded(target))", source: .make,
                        isBuild: target == "all" || target == "build")
        }
    }

    /// `.vscode/tasks.json` (JSON with comments and trailing commas): shell and process tasks with a command.
    static func vscodeTasks(_ text: String) -> [ProjectTask] {
        guard let data = stripJSONC(text).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tasks = object["tasks"] as? [[String: Any]] else { return [] }
        let parsed: [(task: ProjectTask, isDefault: Bool)] = tasks.compactMap { task in
            guard let command = task["command"] as? String, !command.isEmpty else { return nil }
            let args = (task["args"] as? [Any] ?? []).map { argument -> String in
                if let text = argument as? String { return RunPlanner.quoteIfNeeded(text) }
                if let quoted = argument as? [String: Any], let value = quoted["value"] as? String { return RunPlanner.quoteIfNeeded(value) }
                return ""
            }
            let line = ([command] + args.filter { !$0.isEmpty }).joined(separator: " ")
            let group = task["group"]
            let groupKind = (group as? String) ?? ((group as? [String: Any])?["kind"] as? String)
            let isDefault = ((group as? [String: Any])?["isDefault"] as? Bool) == true
            let label = (task["label"] as? String) ?? command
            return (ProjectTask(name: label, command: line, source: .vscode, isBuild: groupKind == "build"), isDefault)
        }
        // The default build task goes first, so ⇧⌘B finds it.
        return parsed.filter { $0.isDefault && $0.task.isBuild }.map(\.task) + parsed.filter { !($0.isDefault && $0.task.isBuild) }.map(\.task)
    }

    /// Removes `//` and `/* */` comments outside strings, and commas before `}` or `]`.
    public static func stripJSONC(_ text: String) -> String {
        var output = ""
        var inString = false
        var escaped = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index) < text.endIndex ? text[text.index(after: index)] : nil
            if inString {
                output.append(character)
                if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { inString = false }
                index = text.index(after: index)
                continue
            }
            if character == "\"" {
                inString = true
                output.append(character)
            } else if character == "/", next == "/" {
                while index < text.endIndex, text[index] != "\n" { index = text.index(after: index) }
                continue
            } else if character == "/", next == "*" {
                index = text.index(index, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
                while index < text.endIndex {
                    if text[index] == "*", text.index(after: index) < text.endIndex, text[text.index(after: index)] == "/" {
                        index = text.index(index, offsetBy: 2)
                        break
                    }
                    index = text.index(after: index)
                }
                continue
            } else {
                output.append(character)
            }
            index = text.index(after: index)
        }
        // Trailing commas.
        return output.replacingOccurrences(of: #",(\s*[}\]])"#, with: "$1", options: .regularExpression)
    }
}

extension RunPlanner {
    /// Leaves plain words alone (`build`, `test:unit`) and single-quotes anything a shell would split or expand.
    public static func quoteIfNeeded(_ text: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.:/=@+,"))
        return !text.isEmpty && text.unicodeScalars.allSatisfy(safe.contains) ? text : quote(text)
    }
}
