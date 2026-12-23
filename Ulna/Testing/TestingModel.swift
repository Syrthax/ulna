import Foundation
import Observation
import UlnaCore

/// The project's tests (SwiftPM, pytest, Go, Cargo, Jest, Vitest): found on request, run one, a group or all,
/// with an outcome per test and the last run's output.
@MainActor
@Observable
final class TestingModel {
    struct Suite: Identifiable {
        let framework: TestFramework
        var items: [TestItem] = []
        var error: String?
        var id: String { framework.rawValue }
        var groups: [(name: String, items: [TestItem])] {
            var order: [String] = []
            var byGroup: [String: [TestItem]] = [:]
            for item in items {
                if byGroup[item.group] == nil { order.append(item.group) }
                byGroup[item.group, default: []].append(item)
            }
            return order.map { ($0, byGroup[$0] ?? []) }
        }
    }

    enum Phase: Equatable { case idle, discovering, running(String) }

    private(set) var suites: [Suite] = []
    private(set) var outcomes: [String: TestOutcome] = [:]
    /// Tests in the run under way.
    private(set) var running: Set<String> = []
    private(set) var phase = Phase.idle
    private(set) var output = ""
    private(set) var lastCommand: String?
    private(set) var discovered = false

    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var task: Task<Void, Never>?

    var passed: Int { outcomes.values.filter { $0 == .passed }.count }
    var failed: Int { outcomes.values.filter { $0 == .failed }.count }
    var total: Int { suites.reduce(0) { $0 + $1.items.count } }

    func setRoot(_ url: URL?) {
        guard url != root else { return }
        cancel()
        root = url
        suites = []
        outcomes = [:]
        output = ""
        discovered = false
    }

    // MARK: - Discovery

    func discover() {
        guard let root, phase == .idle else { return }
        phase = .discovering
        task = Task { [weak self] in
            let environment = await ShellEnvironment.resolve()
            var found: [Suite] = []
            for framework in TestDiscovery.frameworks(in: root) {
                var suite = Suite(framework: framework)
                if let command = TestDiscovery.listCommand(framework) {
                    let result = await Self.execute(command, in: root, environment: environment, timeout: 300)
                    suite.items = TestDiscovery.parseList(framework, output: result?.output ?? "")
                    if suite.items.isEmpty {
                        suite.error = Self.failureSummary(result, command: command)
                    }
                } else {
                    suite.items = await Task.detached { TestDiscovery.scanJavaScriptTests(in: root) }.value
                }
                found.append(suite)
            }
            guard let self, !Task.isCancelled else { return }
            self.suites = found
            self.discovered = true
            self.phase = .idle
        }
    }

    // MARK: - Running

    /// Runs `items` of one framework; all of its tests when `items` is empty.
    func run(_ framework: TestFramework, items: [TestItem] = []) {
        guard let root, phase == .idle else { return }
        let scope = items.isEmpty ? (suites.first { $0.framework == framework }?.items ?? []) : items
        let command = TestDiscovery.runCommand(framework, tests: items)
        phase = .running(items.count == 1 ? items[0].label : framework.rawValue)
        running = Set(scope.map(\.id))
        for item in scope { outcomes[item.id] = nil }
        lastCommand = command.display
        output = "$ \(command.display)\n"
        task = Task { [weak self] in
            let environment = await ShellEnvironment.resolve()
            let result = await Self.execute(command, in: root, environment: environment, timeout: 1800)
            guard let self, !Task.isCancelled else { return }
            let text = (result?.output ?? "") + (result?.error ?? "")
            self.output += text.isEmpty ? Self.failureSummary(result, command: command) : text
            var results = TestDiscovery.parseResults(framework, output: text, tests: scope)
            // One test with no line about it in the output: its exit status says how it went.
            if scope.count == 1, let only = scope.first, results[only.id] == nil, let result {
                results[only.id] = result.succeeded ? .passed : .failed
            }
            for (id, outcome) in results { self.outcomes[id] = outcome }
            self.running = []
            self.phase = .idle
            if self.failed > 0 { Haptics.align() } else { Haptics.confirm() }
        }
    }

    func runAll() {
        guard phase == .idle, let first = suites.first else { return }
        // One framework at a time: chain the rest after each finishes.
        let rest = Array(suites.dropFirst())
        run(first.framework)
        guard !rest.isEmpty else { return }
        let previous = task
        task = Task { [weak self] in
            await previous?.value
            for suite in rest {
                guard let self, !Task.isCancelled else { return }
                self.run(suite.framework)
                await self.task?.value
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        running = []
        phase = .idle
    }

    // MARK: - Process

    private static func execute(_ command: TestCommand, in root: URL, environment: [String: String], timeout: TimeInterval) async -> ProcessResult? {
        var environment = environment
        environment["CI"] = "1"            // Jest/Vitest: no watch mode, no interactive output.
        environment["NO_COLOR"] = "1"
        environment["FORCE_COLOR"] = "0"
        return await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/env"), arguments: [command.program] + command.arguments,
            directory: root, environment: environment, timeout: timeout
        )
    }

    private static func failureSummary(_ result: ProcessResult?, command: TestCommand) -> String {
        guard let result else { return "Couldn't run \(command.program)." }
        if result.timedOut { return "\(command.display) took too long." }
        let text = (result.error.isEmpty ? result.output : result.error).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("No module named pytest") { return "pytest isn't installed: pip install pytest" }
        if result.status == 127 || text.contains("No such file") { return "\(command.program) isn't installed or isn't on PATH." }
        let tail = text.split(separator: "\n").suffix(3).joined(separator: "\n")
        return tail.isEmpty ? "No tests found." : tail
    }
}
