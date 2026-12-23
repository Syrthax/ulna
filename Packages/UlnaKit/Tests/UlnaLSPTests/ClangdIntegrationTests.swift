import Foundation
import Testing
@testable import UlnaCore
@testable import UlnaLSP

/// Talks to the real clangd from Xcode. Skipped when clangd isn't available.
@Suite(.serialized)
struct ClangdIntegrationTests {
    private static var clangdPath: String {
        let environment = ProcessInfo.processInfo.environment
        return ShellEnvironment.augmentedPath(environment["PATH"] ?? "")
    }

    private func makeFixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-clangd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("main.c")
        return (root, file)
    }

    @Test(.timeLimit(.minutes(1)))
    func completionDiagnosticsAndCrashRecovery() async throws {
        guard let config = ServerRegistry.config(for: LanguageID("c"), path: Self.clangdPath) else {
            Issue.record("clangd not found; skipping")
            return
        }
        let (root, file) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "struct point { int xcoord; int ycoord; };\nint main(void) {\n  struct point p;\n  p.\n  undefined_fn();\n}\n"
        try text.write(to: file, atomically: true, encoding: .utf8)

        let server = LanguageServer(config: config, root: root, environment: ProcessInfo.processInfo.environment)
        let events = server.events
        await server.start()
        #expect(await server.state == .running)
        await server.open(file, languageID: LanguageID("c"), version: 1, text: text)

        // Completion after `p.` lists the struct's fields.
        let result = await server.completion(file, at: TextPosition(line: 3, character: 4), triggerCharacter: ".")
        let labels = result.items.map { $0.filterText }
        #expect(labels.contains("xcoord") && labels.contains("ycoord"), "got \(labels)")

        // Diagnostics arrive for the broken lines.
        var gotDiagnostics = false
        var states: [ServerState] = []
        let pid = try #require(await server.processIdentifier)

        // Kill -9 the server once diagnostics arrive, then expect an automatic restart.
        for await event in events {
            switch event {
            case .diagnostics(_, _, let diagnostics) where !diagnostics.isEmpty && !gotDiagnostics:
                gotDiagnostics = true
                states.removeAll()
                kill(pid, SIGKILL)
            case .state(let state) where gotDiagnostics:
                states.append(state)
            default: break
            }
            if gotDiagnostics, states.last == .running { break }
        }
        #expect(gotDiagnostics)
        #expect(states.contains { if case .restarting = $0 { true } else { false } }, "states: \(states)")

        // After the restart, the document was re-opened and features work again.
        let again = await server.completion(file, at: TextPosition(line: 3, character: 4), triggerCharacter: ".")
        #expect(again.items.contains { $0.filterText == "xcoord" })
        await server.stop()
        #expect(await server.state == .stopped)
    }

    @Test(.timeLimit(.minutes(1)))
    func inlayHintsNameParameters() async throws {
        guard let config = ServerRegistry.config(for: LanguageID("c"), path: Self.clangdPath) else {
            Issue.record("clangd not found; skipping")
            return
        }
        let (root, file) = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "int area(int width, int height) { return width * height; }\nint main(void) { return area(3, 4); }\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let server = LanguageServer(config: config, root: root, environment: ProcessInfo.processInfo.environment)
        await server.start()
        defer { Task { await server.stop() } }
        await server.open(file, languageID: LanguageID("c"), version: 1, text: text)
        var hints: [InlayHint] = []
        for _ in 0..<20 where hints.isEmpty {
            hints = await server.inlayHints(file, in: TextSpan(start: TextPosition(line: 0, character: 0), end: TextPosition(line: 2, character: 0)))
            if hints.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
        }
        let labels = hints.map(\.label)
        #expect(labels.contains { $0.hasPrefix("width") } && labels.contains { $0.hasPrefix("height") }, "got \(labels)")
        #expect(hints.first { $0.label.hasPrefix("width") }?.position == TextPosition(line: 1, character: 29))
    }

    @Test func missingExecutableFailsGracefully() async {
        let config = ServerConfig(id: "nope", name: "Nope", languages: [LanguageID("c")],
                                  executable: URL(fileURLWithPath: "/nonexistent/server"))
        let server = LanguageServer(config: config, root: FileManager.default.temporaryDirectory, environment: [:])
        await server.start()
        if case .failed = await server.state {} else { Issue.record("expected failed state") }
        let result = await server.completion(URL(fileURLWithPath: "/x.c"), at: TextPosition(line: 0, character: 0),
                                             triggerCharacter: nil)
        #expect(result.items.isEmpty)
    }

    @Test func serverThatExitsImmediatelyGivesUp() async throws {
        // `/usr/bin/false` exits at once: a crash loop the policy must stop.
        let config = ServerConfig(id: "false", name: "False", languages: [LanguageID("c")],
                                  executable: URL(fileURLWithPath: "/usr/bin/false"))
        let server = LanguageServer(config: config, root: FileManager.default.temporaryDirectory, environment: [:])
        let events = server.events
        Task { await server.start() }
        var sawFailed = false
        for await event in events {
            if case .state(.failed) = event { sawFailed = true; break }
        }
        #expect(sawFailed)
    }
}
