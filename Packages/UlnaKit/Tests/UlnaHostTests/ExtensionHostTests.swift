import Foundation
import Testing
import UlnaLSP
@testable import UlnaHost

/// Collects host events for assertions.
actor EventLog {
    var events: [ExtensionHostEvent] = []
    func add(_ event: ExtensionHostEvent) { events.append(event) }
    func waitForCount(_ count: Int, timeout: Double = 20, _ match: @Sendable (ExtensionHostEvent) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if events.filter(match).count >= count { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    func wait(timeout: Double = 15, _ match: @Sendable (ExtensionHostEvent) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if events.contains(where: match) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}

@Suite struct ExtensionHostTests {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let script = root.deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Ulna/ExtensionHost/host.js")

    private func makeClient(extensions: URL, messages: LockedBox<[String]>) async throws -> (ExtensionHostClient, EventLog, URL)? {
        guard let node = await NodeLocator.locate(), await NodeLocator.majorVersion(of: node) ?? 0 >= NodeLocator.minimumMajorVersion else { return nil }
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-hostdata-\(UUID().uuidString)")
        let client = ExtensionHostClient(
            configuration: HostConfiguration(nodeURL: node, scriptURL: Self.script, extensionsRoot: extensions, dataRoot: data, workspaceFolder: nil),
            requestHandler: { method, params in
                if method == "window/showMessage" {
                    messages.mutate { $0.append(params?["message"]?.string ?? "") }
                    return .success(.string("Yes"))
                }
                return .failure(.methodNotFound(method))
            }
        )
        let log = EventLog()
        Task { for await event in client.events { await log.add(event) } }
        return (client, log, data)
    }

    private func installFixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-hostext-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("ulna-test.fixture-1.0.0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["package.json", "extension.js"] {
            try FileManager.default.copyItem(at: Self.root.appendingPathComponent("Fixture/\(name)"), to: folder.appendingPathComponent(name))
        }
        return root
    }

    @Test func runsAnExtensionEndToEnd() async throws {
        let extensions = try installFixture()
        defer { try? FileManager.default.removeItem(at: extensions) }
        let messages = LockedBox<[String]>([])
        guard let (client, log, data) = try await makeClient(extensions: extensions, messages: messages) else { return }
        defer { try? FileManager.default.removeItem(at: data) }
        await client.start()

        #expect(await log.wait { if case .extensionStatus("ulna-test.fixture", "active", _) = $0 { true } else { false } })
        #expect(await log.wait { if case .loaded(let list, let commands, _) = $0 { list.count == 1 && commands.first?.title == "Say Hello" } else { false } })
        #expect(await log.wait { if case .statusItem(let item, true) = $0 { item.text.contains("fixture") && item.command == "fixture.hello" } else { false } })
        #expect(await log.wait { if case .output(_, let text) = $0 { text.contains("hello from fixture") } else { false } })

        // A command that asks the app a question and returns the answer.
        let result = try await client.execute(command: "fixture.hello", arguments: [.string("Ann")])
        #expect(result.string == "chose:Yes")
        #expect(messages.value == ["Hello Ann"])

        // A throwing command reports an error instead of killing the host.
        await #expect(throws: RPCError.self) { _ = try await client.execute(command: "fixture.boom") }
        await #expect(throws: RPCError.self) { _ = try await client.execute(command: "no.such.command") }
        #expect(try await client.execute(command: "fixture.hello").string == "chose:Yes")

        // Documents flow to extensions; their diagnostics, hover and completions flow back.
        await client.openDocument(uri: "file:///tmp/a.txt", languageId: "plaintext", version: 1, text: "hello world")
        #expect(await log.wait { if case .diagnostics(_, "fixture", let items) = $0 { items.first?.message == "saw 11 chars" && items.first?.severity == .warning } else { false } })
        #expect(await client.hover(uri: "file:///tmp/a.txt", line: 2, character: 4) == ["hover 2:4 hi"])
        #expect(await client.completions(uri: "file:///tmp/a.txt", line: 0, character: 0).map(\.label) == ["fixtureItem"])
        await client.shutdown()
    }

    @Test func restartsAfterCrashAndReplaysDocuments() async throws {
        let extensions = try installFixture()
        defer { try? FileManager.default.removeItem(at: extensions) }
        let messages = LockedBox<[String]>([])
        guard let (client, log, data) = try await makeClient(extensions: extensions, messages: messages) else { return }
        defer { try? FileManager.default.removeItem(at: data) }
        await client.start()
        #expect(await log.wait { if case .state(.running) = $0 { true } else { false } })
        await client.openDocument(uri: "file:///tmp/b.txt", languageId: "plaintext", version: 1, text: "abc")
        // Kill the host process from outside.
        let pid = await client.processIdentifier
        #expect(pid != nil)
        if let pid { kill(pid, SIGKILL) }
        #expect(await log.wait { if case .state(.restarting) = $0 { true } else { false } })
        // A second "running" means the new host finished starting and replayed the document.
        #expect(await log.waitForCount(2) { if case .state(.running) = $0 { true } else { false } })
        #expect(await log.waitForCount(2) { if case .diagnostics(_, "fixture", let items) = $0 { items.first?.message == "saw 3 chars" } else { false } })
        // Hover works again after the restart because the document was replayed.
        #expect(await client.hover(uri: "file:///tmp/b.txt", line: 0, character: 0) == ["hover 0:0 hi"])
        await client.shutdown()
    }

    @Test func nodeLocatorFindsNode() async {
        let node = await NodeLocator.locate()
        if let node { #expect(await NodeLocator.majorVersion(of: node) != nil) }
    }
}

final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}
