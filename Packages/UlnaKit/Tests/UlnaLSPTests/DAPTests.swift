import Foundation
import Testing
@testable import UlnaCore
@testable import UlnaLSP

/// A scripted debug adapter on the other end of an in-memory transport.
private final class FakeAdapter: @unchecked Sendable {
    let transport: InMemoryTransport
    private var framer = MessageFramer()
    private let lock = NSLock()
    private(set) var received: [JSONValue] = []

    init(_ transport: InMemoryTransport) { self.transport = transport }

    func run(_ respond: @escaping @Sendable (JSONValue) -> [JSONValue]) {
        Task {
            for await chunk in transport.incoming {
                let bodies = lock.withLock { framer.append(chunk) }
                for body in bodies {
                    guard let message = JSONValue.decode(body) else { continue }
                    lock.withLock { received.append(message) }
                    for reply in respond(message) { try? transport.send(MessageFramer.frame(reply.encoded())) }
                }
            }
        }
    }

    func send(_ message: JSONValue) { try? transport.send(MessageFramer.frame(message.encoded())) }
}

struct DAPConnectionTests {
    @Test func requestGetsBodyAndEventsArrive() async throws {
        let (client, server) = InMemoryTransport.pair()
        let adapter = FakeAdapter(server)
        adapter.run { message in
            guard message["type"]?.string == "request", let seq = message["seq"] else { return [] }
            return [
                ["type": "event", "event": "initialized", "seq": 1],
                ["type": "response", "request_seq": seq, "success": true, "command": message["command"] ?? .null,
                 "body": ["supportsConfigurationDoneRequest": true]],
            ]
        }
        let connection = DAPConnection(transport: client, name: "test")
        let events = EventLog()
        await connection.setHandlers(event: { name, _ in await events.add(name) }, reverseRequest: nil)
        await connection.start()
        let body = try await connection.request("initialize", arguments: ["adapterID": "test"])
        #expect(body["supportsConfigurationDoneRequest"]?.bool == true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await events.names == ["initialized"])
    }

    @Test func failedResponseThrowsAdapterMessage() async {
        let (client, server) = InMemoryTransport.pair()
        FakeAdapter(server).run { message in
            [["type": "response", "request_seq": message["seq"] ?? .null, "success": false, "command": "launch",
              "body": ["error": ["format": "No program {name}", "variables": ["name": "x"]]]]]
        }
        let connection = DAPConnection(transport: client, name: "test")
        await connection.start()
        await #expect(throws: DAPError("No program x")) { try await connection.request("launch") }
    }

    @Test func closingFailsPendingRequests() async {
        let (client, _) = InMemoryTransport.pair()
        let connection = DAPConnection(transport: client, name: "test")
        await connection.start()
        let pending = Task { try await connection.request("threads") }
        try? await Task.sleep(for: .milliseconds(20))
        await connection.close()
        await #expect(throws: DAPError.connectionClosed) { try await pending.value }
    }

    @Test func reverseRequestsAreAnswered() async throws {
        let (client, server) = InMemoryTransport.pair()
        let adapter = FakeAdapter(server)
        adapter.run { _ in [] }
        let connection = DAPConnection(transport: client, name: "test")
        await connection.setHandlers(event: nil, reverseRequest: { _, _ in .failure(DAPError("no")) })
        await connection.start()
        adapter.send(["type": "request", "seq": 7, "command": "runInTerminal", "arguments": [:]])
        try await Task.sleep(for: .milliseconds(80))
        let reply = adapter.received.first { $0["type"]?.string == "response" }
        #expect(reply?["request_seq"]?.int == 7)
        #expect(reply?["success"]?.bool == false)
    }
}

private actor EventLog {
    private(set) var names: [String] = []
    func add(_ name: String) { names.append(name) }
}

struct DebugPlanTests {
    private let build = URL(fileURLWithPath: "/tmp/build")

    @Test func nativeLanguagesBuildWithDebugInfo() throws {
        let plan = try #require(DebugPlan.plan(for: URL(fileURLWithPath: "/p/main.c"), language: LanguageID("c"), buildDirectory: build))
        #expect(plan.adapter == .lldb)
        #expect(plan.build?.contains("-g") == true)
        #expect(plan.launch["program"]?.string == "/tmp/build/main-debug")
        #expect(plan.launch["cwd"]?.string == "/p")
    }

    @Test func pythonUsesDebugpyWithoutBuild() throws {
        let plan = try #require(DebugPlan.plan(for: URL(fileURLWithPath: "/p/a.py"), language: LanguageID("python"), buildDirectory: build))
        #expect(plan.adapter == .debugpy)
        #expect(plan.build == nil)
        #expect(plan.launch["program"]?.string == "/p/a.py")
    }

    @Test func unsupportedLanguageHasNoPlan() {
        #expect(DebugPlan.plan(for: URL(fileURLWithPath: "/p/a.txt"), language: .plaintext, buildDirectory: build) == nil)
    }
}

struct BreakpointShiftTests {
    @Test func linesBelowMoveWithInsertedLines() {
        #expect(BreakpointShift.shift([2, 10], editLine: 5, removedLines: 0, addedLines: 3) == [2, 13])
    }

    @Test func deletedLinesCollapseOntoTheEditLine() {
        #expect(BreakpointShift.shift([6, 7, 20], editLine: 5, removedLines: 3, addedLines: 0) == [5, 17])
    }

    @Test func newlineAtStartOfBreakpointLinePushesItDown() {
        #expect(BreakpointShift.shift([4], editLine: 4, removedLines: 0, addedLines: 1, atLineStart: true) == [5])
        #expect(BreakpointShift.shift([4], editLine: 4, removedLines: 0, addedLines: 1) == [4])
    }

    @Test func sameLineEditsChangeNothing() {
        #expect(BreakpointShift.shift([1, 2], editLine: 1, removedLines: 0, addedLines: 0) == [1, 2])
    }
}
