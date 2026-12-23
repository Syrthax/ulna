import Foundation

/// The test frameworks the Testing sidebar understands.
public enum TestFramework: String, Sendable, CaseIterable {
    case swift = "Swift", pytest, go = "Go", cargo = "Cargo", jest = "Jest", vitest = "Vitest"
}

/// One test: a function, method or `it(...)` block.
public struct TestItem: Sendable, Hashable, Identifiable {
    /// What the framework calls it in full (`Module.Suite/test()`, `tests/a.py::test_x`, `mod::name`…).
    public var id: String
    /// Shown in the list: the test's own name.
    public var label: String
    /// Its file, suite, package or module: tests are grouped by this.
    public var group: String
    /// A file to open, relative to the project root, when known.
    public var file: String?
    /// One-based line, when known.
    public var line: Int?

    public init(id: String, label: String, group: String, file: String? = nil, line: Int? = nil) {
        self.id = id
        self.label = label
        self.group = group
        self.file = file
        self.line = line
    }
}

public enum TestOutcome: String, Sendable { case passed, failed, skipped }

/// A program to run, by name on the user's PATH.
public struct TestCommand: Sendable, Equatable {
    public var program: String
    public var arguments: [String]
    public var display: String { ([program] + arguments).joined(separator: " ") }
}

/// Finding and running tests: which frameworks a folder uses, the command that lists its tests and the parser for
/// that listing, and the command that runs some (or all) of them and the parser for its results. Commands only:
/// running them is the app's job.
public enum TestDiscovery {
    // MARK: - Frameworks

    public static func frameworks(in root: URL) -> [TestFramework] {
        let fileManager = FileManager.default
        func exists(_ name: String) -> Bool { fileManager.fileExists(atPath: root.appendingPathComponent(name).path) }
        var found: [TestFramework] = []
        if exists("Package.swift") { found.append(.swift) }
        if exists("Cargo.toml") { found.append(.cargo) }
        if exists("go.mod") { found.append(.go) }
        let pythonMarkers = ["pytest.ini", "pyproject.toml", "setup.cfg", "tox.ini", "conftest.py"]
        if pythonMarkers.contains(where: exists) || hasPythonTests(root) { found.append(.pytest) }
        if let data = try? Data(contentsOf: root.appendingPathComponent("package.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let deps = ["dependencies", "devDependencies"].compactMap { json[$0] as? [String: Any] }.flatMap(\.keys)
            if deps.contains("vitest") { found.append(.vitest) } else if deps.contains("jest") { found.append(.jest) }
        }
        return found
    }

    private static func hasPythonTests(_ root: URL) -> Bool {
        let candidates = [root, root.appendingPathComponent("tests"), root.appendingPathComponent("test")]
        return candidates.contains { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains {
                ($0.hasPrefix("test_") || $0.hasSuffix("_test.py")) && $0.hasSuffix(".py")
            }
        }
    }

    // MARK: - Listing

    /// The command that prints the tests, or nil when they're found by reading files (Jest, Vitest).
    public static func listCommand(_ framework: TestFramework) -> TestCommand? {
        switch framework {
        case .swift: TestCommand(program: "swift", arguments: ["test", "list"])
        case .pytest: TestCommand(program: "python3", arguments: ["-m", "pytest", "--collect-only", "-q"])
        case .go: TestCommand(program: "go", arguments: ["test", "-list", ".", "./..."])
        case .cargo: TestCommand(program: "cargo", arguments: ["test", "--", "--list"])
        case .jest, .vitest: nil
        }
    }

    public static func parseList(_ framework: TestFramework, output: String) -> [TestItem] {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        switch framework {
        case .swift:
            // `Module.Suite/test()` (Swift Testing) or `Module.Class/testName` (XCTest).
            return lines.compactMap { line in
                guard let slash = line.lastIndex(of: "/"), !line.contains(" "), line.first?.isLetter == true else { return nil }
                return TestItem(id: line, label: String(line[line.index(after: slash)...]), group: String(line[..<slash]))
            }
        case .pytest:
            return lines.compactMap { line in
                guard let separator = line.range(of: "::"), !line.hasPrefix("=") else { return nil }
                let file = String(line[..<separator.lowerBound])
                return TestItem(id: line, label: String(line[separator.upperBound...]), group: file, file: file)
            }
        case .go:
            // Names, then `ok  \tpackage\t0.1s` for the package they belong to.
            var items: [TestItem] = []
            var pending: [String] = []
            for line in lines {
                if line.hasPrefix("ok ") || line.hasPrefix("? ") {
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    let package = fields.count > 1 ? String(fields[1]) : "."
                    items += pending.map { TestItem(id: "\(package) \($0)", label: $0, group: package) }
                    pending = []
                } else if ["Test", "Example", "Fuzz"].contains(where: line.hasPrefix), !line.contains(" ") {
                    pending.append(line)
                }
            }
            return items + pending.map { TestItem(id: ". \($0)", label: $0, group: ".") }
        case .cargo:
            return lines.compactMap { line in
                guard line.hasSuffix(": test") else { return nil }
                let path = String(line.dropLast(": test".count))
                let parts = path.components(separatedBy: "::")
                return TestItem(id: path, label: parts.last ?? path, group: parts.count > 1 ? parts.dropLast().joined(separator: "::") : "crate")
            }
        case .jest, .vitest:
            return []
        }
    }

    /// Jest and Vitest tests, read from `*.test.*` / `*.spec.*` files (listing them would mean running them).
    public static func scanJavaScriptTests(in root: URL, limit: Int = 400) -> [TestItem] {
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        let skipped: Set<String> = ["node_modules", "dist", "build", "coverage", ".next", "out"]
        var items: [TestItem] = []
        var files = 0
        while let url = walker.nextObject() as? URL {
            if skipped.contains(url.lastPathComponent) { walker.skipDescendants(); continue }
            let name = url.lastPathComponent
            guard name.range(of: #"\.(test|spec)\.[cm]?[jt]sx?$"#, options: .regularExpression) != nil,
                  (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 < 500_000,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            files += 1
            if files > limit { break }
            let relative = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            items += javaScriptTests(text, file: relative)
        }
        return items
    }

    static func javaScriptTests(_ text: String, file: String) -> [TestItem] {
        let pattern = #"^\s*(?:it|test)(?:\.only|\.skip|\.concurrent)?\s*\(\s*(['"`])(.+?)\1"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var items: [TestItem] = []
        for (number, line) in text.components(separatedBy: "\n").enumerated() {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let nameRange = Range(match.range(at: 2), in: line) else { continue }
            let name = String(line[nameRange])
            items.append(TestItem(id: "\(file)#\(number + 1)", label: name, group: file, file: file, line: number + 1))
        }
        return items
    }

    // MARK: - Running

    /// The command that runs `tests` (all of the framework's tests when empty).
    public static func runCommand(_ framework: TestFramework, tests: [TestItem]) -> TestCommand {
        switch framework {
        case .swift:
            var arguments = ["test"]
            if !tests.isEmpty {
                // Unanchored: Swift Testing matches against its own longer identifiers.
                let pattern = tests.map { NSRegularExpression.escapedPattern(for: $0.id) }.joined(separator: "|")
                arguments += ["--filter", pattern]
            }
            return TestCommand(program: "swift", arguments: arguments)
        case .pytest:
            return TestCommand(program: "python3", arguments: ["-m", "pytest", "-rA", "-q"] + tests.map(\.id))
        case .go:
            guard !tests.isEmpty else { return TestCommand(program: "go", arguments: ["test", "-v", "./..."]) }
            let packages = Array(Set(tests.map(\.group))).sorted()
            let names = tests.map { NSRegularExpression.escapedPattern(for: $0.label) }.joined(separator: "|")
            return TestCommand(program: "go", arguments: ["test", "-v", "-run", "^(\(names))$"] + packages)
        case .cargo:
            guard tests.count == 1, let test = tests.first else { return TestCommand(program: "cargo", arguments: ["test"]) }
            return TestCommand(program: "cargo", arguments: ["test", test.id, "--", "--exact"])
        case .jest, .vitest:
            let base = framework == .jest ? ["jest", "--verbose"] : ["vitest", "run", "--reporter=verbose"]
            let files = Array(Set(tests.compactMap(\.file))).sorted()
            var arguments = base + files
            if tests.count == 1, let test = tests.first {
                arguments += ["-t", "^" + NSRegularExpression.escapedPattern(for: test.label) + "$"]
            }
            return TestCommand(program: "npx", arguments: arguments)
        }
    }

    /// Per-test outcomes found in a run's output, keyed by `TestItem.id`. Tests it doesn't mention are left out.
    public static func parseResults(_ framework: TestFramework, output: String, tests: [TestItem]) -> [String: TestOutcome] {
        var results: [String: TestOutcome] = [:]
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        func mark(label: String, _ outcome: TestOutcome, group: String? = nil) {
            for test in tests where test.label == label && (group == nil || test.group == group || test.group.hasSuffix(group ?? "")) {
                // A failure anywhere wins over a pass elsewhere (parameterised runs).
                if results[test.id] != .failed { results[test.id] = outcome }
            }
        }
        switch framework {
        case .swift:
            for line in lines {
                // XCTest: Test Case '-[Module.Class testName]' passed (0.001 seconds).
                if let open = line.range(of: "Test Case '-["), let close = line.range(of: "]'", range: open.upperBound..<line.endIndex) {
                    let inner = line[open.upperBound..<close.lowerBound].split(separator: " ")
                    guard inner.count == 2 else { continue }
                    let outcome: TestOutcome? = line.hasSuffix("passed") || line.contains("' passed") ? .passed
                        : (line.contains("' failed") ? .failed : (line.contains("' skipped") ? .skipped : nil))
                    if let outcome { mark(label: String(inner[1]), outcome, group: String(inner[0])) }
                    continue
                }
                // Swift Testing: ✔ Test name() passed after … / ✘ Test name() failed … / ➜ Test name() skipped.
                for (symbol, outcome) in [("✔ Test ", TestOutcome.passed), ("✘ Test ", .failed), ("➜ Test ", .skipped)] {
                    guard let start = line.range(of: symbol) else { continue }
                    let rest = line[start.upperBound...]
                    guard let end = rest.range(of: " passed") ?? rest.range(of: " failed") ?? rest.range(of: " recorded")
                        ?? rest.range(of: " skipped") else { continue }
                    var name = String(rest[..<end.lowerBound])
                    if name.hasPrefix("\""), name.hasSuffix("\""), name.count > 1 { name = String(name.dropFirst().dropLast()) }
                    mark(label: name, outcome)
                }
            }
        case .pytest:
            for line in lines {
                for (prefix, outcome) in [("PASSED ", TestOutcome.passed), ("FAILED ", .failed), ("ERROR ", .failed), ("SKIPPED ", .skipped)]
                where line.hasPrefix(prefix) {
                    var id = String(line.dropFirst(prefix.count))
                    if let dash = id.range(of: " - ") { id = String(id[..<dash.lowerBound]) }
                    if let test = tests.first(where: { $0.id == id || id.hasPrefix($0.id + "[") }), results[test.id] != .failed {
                        results[test.id] = outcome
                    }
                }
            }
        case .go:
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                for (prefix, outcome) in [("--- PASS: ", TestOutcome.passed), ("--- FAIL: ", .failed), ("--- SKIP: ", .skipped)]
                where trimmed.hasPrefix(prefix) {
                    let name = trimmed.dropFirst(prefix.count).split(separator: " ").first.map(String.init) ?? ""
                    mark(label: name.split(separator: "/").first.map(String.init) ?? name, outcome)
                }
            }
        case .cargo:
            for line in lines where line.hasPrefix("test ") {
                let body = line.dropFirst("test ".count)
                guard let dots = body.range(of: " ... ") else { continue }
                let path = String(body[..<dots.lowerBound])
                let verdict = body[dots.upperBound...]
                let outcome: TestOutcome = verdict.hasPrefix("ok") ? .passed : (verdict.hasPrefix("ignored") ? .skipped : .failed)
                if let test = tests.first(where: { $0.id == path }) { results[test.id] = outcome }
            }
        case .jest, .vitest:
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let pairs: [(String, TestOutcome)] = [("✓ ", .passed), ("√ ", .passed), ("✕ ", .failed), ("× ", .failed), ("↓ ", .skipped), ("○ ", .skipped)]
                for (symbol, outcome) in pairs where trimmed.hasPrefix(symbol) {
                    var name = String(trimmed.dropFirst(symbol.count))
                    // Vitest: `file > describe > name 3ms`; Jest: `name (3 ms)`.
                    if let last = name.components(separatedBy: " > ").last { name = last }
                    if let timing = name.range(of: #"\s+(\(\d+(\.\d+)?\s?ms\)|\d+(\.\d+)?\s?ms)$"#, options: .regularExpression) {
                        name = String(name[..<timing.lowerBound])
                    }
                    mark(label: name, outcome)
                }
            }
        }
        return results
    }
}
