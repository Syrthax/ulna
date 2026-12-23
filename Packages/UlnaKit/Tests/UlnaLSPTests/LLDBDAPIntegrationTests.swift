import Foundation
import Testing
@testable import UlnaCore
@testable import UlnaLSP

/// Drives the real lldb-dap through the same sequence Ulna's debugger uses. Skipped without Xcode's lldb-dap.
struct LLDBDAPIntegrationTests {
    private static var lldbDAP: URL? {
        let candidate = URL(fileURLWithPath: "/Applications/Xcode.app/Contents/Developer/usr/bin/lldb-dap")
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    private actor Events {
        var stopped: [JSONValue] = []
        var initialized = false
        var output = ""
        func add(_ event: String, _ body: JSONValue?) {
            switch event {
            case "stopped": stopped.append(body ?? .null)
            case "initialized": initialized = true
            case "output": output += body?["output"]?.string ?? ""
            default: break
            }
        }
    }

    @Test(.enabled(if: lldbDAP != nil), .timeLimit(.minutes(1)))
    func stopsAtBreakpointAndReadsLocals() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-dap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("main.c")
        try """
        #include <stdio.h>
        int main(void) {
            int answer = 41;
            answer += 1;
            printf("%d\\n", answer);
            return 0;
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        let plan = try #require(DebugPlan.plan(for: source, language: LanguageID("c"), buildDirectory: folder))
        let build = try #require(plan.build)
        let built = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/xcrun"), arguments: build, directory: folder,
                                            environment: nil, timeout: 60)
        try #require(built?.succeeded == true, "clang failed: \(built?.error ?? "")")

        let transport = ProcessTransport(name: "lldb-dap", executable: try #require(Self.lldbDAP), arguments: [],
                                         environment: nil, directory: folder)
        try transport.start()
        let connection = DAPConnection(transport: transport, name: "lldb-dap")
        let events = Events()
        await connection.setHandlers(event: { await events.add($0, $1) }, reverseRequest: nil)
        await connection.start()
        defer { Task { await connection.close() } }

        _ = try await connection.request("initialize", arguments: [
            "clientID": "ulna", "adapterID": "lldb", "linesStartAt1": true, "columnsStartAt1": true, "pathFormat": "path",
        ])
        let launch = Task { try await connection.request("launch", arguments: plan.launch) }
        for _ in 0..<100 where !(await events.initialized) { try await Task.sleep(for: .milliseconds(50)) }
        let breakpoints = try await connection.request("setBreakpoints", arguments: [
            "source": ["path": .string(DebugPlan.canonicalPath(source))], "breakpoints": [["line": 4]],
        ])
        #expect(breakpoints["breakpoints"]?[0]?["verified"]?.bool == true)
        _ = try await connection.request("configurationDone")
        _ = try await launch.value

        for _ in 0..<200 where await events.stopped.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let stop = try #require(await events.stopped.first)
        let thread = try #require(stop["threadId"]?.int)
        let stack = try await connection.request("stackTrace", arguments: ["threadId": .int(thread)])
        #expect(stack["stackFrames"]?[0]?["line"]?.int == 4)
        let frame = try #require(stack["stackFrames"]?[0]?["id"]?.int)
        let scopes = try await connection.request("scopes", arguments: ["frameId": .int(frame)])
        let locals = try #require(scopes["scopes"]?[0]?["variablesReference"]?.int)
        let variables = try await connection.request("variables", arguments: ["variablesReference": .int(locals)])
        let answer = variables["variables"]?.array?.first { $0["name"]?.string == "answer" }
        #expect(answer?["value"]?.string == "41")

        _ = try await connection.request("next", arguments: ["threadId": .int(thread)])
        for _ in 0..<200 where await events.stopped.count < 2 { try await Task.sleep(for: .milliseconds(50)) }
        let after = try await connection.request("evaluate", arguments: ["expression": "answer", "frameId": .int(frame), "context": "repl"])
        #expect(after["result"]?.string?.contains("42") == true)
        _ = try? await connection.request("disconnect", arguments: ["terminateDebuggee": true], timeout: .seconds(3))
    }
}
