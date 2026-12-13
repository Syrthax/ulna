import Foundation
import Testing
@testable import UlnaCore
@testable import UlnaLSP

struct FramerTests {
    private func frame(_ json: String) -> Data { MessageFramer.frame(Data(json.utf8)) }

    @Test func splitsAcrossChunksAndJoinsMany() {
        var framer = MessageFramer()
        var stream = frame(#"{"a":1}"#)
        stream.append(frame(#"{"b":2}"#))
        var bodies: [Data] = []
        for byte in stream { bodies += framer.append(Data([byte])) } // worst case: one byte at a time
        #expect(bodies.map { String(decoding: $0, as: UTF8.self) } == [#"{"a":1}"#, #"{"b":2}"#])
    }

    @Test func resyncsAfterGarbageHeader() {
        var framer = MessageFramer()
        var stream = Data("garbage line\r\n\r\n".utf8)
        stream.append(frame(#"{"ok":true}"#))
        let bodies = framer.append(stream)
        #expect(bodies.count == 1)
    }

    @Test func handlesUnicodeByteLengths() {
        var framer = MessageFramer()
        let bodies = framer.append(frame(#"{"t":"é😀"}"#))
        #expect(JSONValue.decode(bodies[0])?["t"]?.string == "é😀")
    }

    @Test func rejectsHugeLength() {
        var framer = MessageFramer()
        var stream = Data("Content-Length: 999999999999\r\n\r\n".utf8)
        stream.append(frame(#"{"x":1}"#))
        #expect(framer.append(stream).count == 1)
    }
}

/// A scripted fake server on the other end of an in-memory transport.
private actor FakeServer {
    let transport: InMemoryTransport
    var framer = MessageFramer()
    var received: [JSONValue] = []
    let behaviour: @Sendable (JSONValue) -> [JSONValue]

    init(transport: InMemoryTransport, behaviour: @escaping @Sendable (JSONValue) -> [JSONValue]) {
        self.transport = transport
        self.behaviour = behaviour
    }

    func run() async {
        for await chunk in transport.incoming {
            for body in framer.append(chunk) {
                guard let message = JSONValue.decode(body) else { continue }
                received.append(message)
                for reply in behaviour(message) { try? transport.send(MessageFramer.frame(reply.encoded())) }
            }
        }
    }

    func sendRaw(_ data: Data) { try? transport.send(data) }
}

struct JSONRPCTests {
    @Test func requestResponseAndPeerError() async throws {
        let (client, server) = InMemoryTransport.pair()
        let fake = FakeServer(transport: server) { message in
            guard let id = message["id"] else { return [] }
            if message["method"]?.string == "fail" {
                return [["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": "nope"]]]
            }
            return [["jsonrpc": "2.0", "id": id, "result": ["echo": message["params"] ?? .null]]]
        }
        Task { await fake.run() }
        let connection = JSONRPCConnection(transport: client, name: "test")
        await connection.start()

        let result = try await connection.request("echo", params: ["x": 1])
        #expect(result["echo"]?["x"]?.int == 1)

        await #expect(throws: RPCError.self) { try await connection.request("fail") }
        await connection.close()
    }

    @Test func timeoutSendsCancelAndIgnoresLateReply() async throws {
        let (client, server) = InMemoryTransport.pair()
        let fake = FakeServer(transport: server) { _ in [] } // never answers
        Task { await fake.run() }
        let connection = JSONRPCConnection(transport: client, name: "test")
        await connection.start()

        do {
            _ = try await connection.request("slow", timeout: .milliseconds(100))
            Issue.record("expected timeout")
        } catch let error as RPCError {
            #expect(error == .timedOut)
        }
        // Late reply for id 1 must be ignored, not crash.
        await fake.sendRaw(MessageFramer.frame((["jsonrpc": "2.0", "id": 1, "result": nil] as JSONValue).encoded()))
        try await Task.sleep(for: .milliseconds(100))
        let methods = await fake.received.compactMap { $0["method"]?.string }
        #expect(methods.contains("$/cancelRequest"))
        await connection.close()
    }

    @Test func closedConnectionFailsPendingRequests() async {
        let (client, server) = InMemoryTransport.pair()
        let connection = JSONRPCConnection(transport: client, name: "test")
        await connection.start()
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            server.close()
        }
        do {
            _ = try await connection.request("never", timeout: .seconds(10))
            Issue.record("expected failure")
        } catch let error as RPCError {
            #expect(error == .connectionClosed)
        } catch {
            Issue.record("unexpected \(error)")
        }
        await #expect(throws: RPCError.self) { try await connection.request("after-close") }
    }

    @Test func answersPeerRequestsAndSurvivesGarbage() async throws {
        let (client, server) = InMemoryTransport.pair()
        let fake = FakeServer(transport: server) { _ in [] }
        Task { await fake.run() }
        let connection = JSONRPCConnection(transport: client, name: "test")
        await connection.setHandlers(notification: nil) { method, _ in
            method == "known" ? .success("ok") : .failure(.methodNotFound(method))
        }
        await connection.start()

        await fake.sendRaw(MessageFramer.frame(Data("{not json".utf8)))
        await fake.sendRaw(MessageFramer.frame((["jsonrpc": "2.0", "id": 7, "method": "known"] as JSONValue).encoded()))
        await fake.sendRaw(MessageFramer.frame((["jsonrpc": "2.0", "id": "s", "method": "unknown"] as JSONValue).encoded()))
        try await Task.sleep(for: .milliseconds(200))

        let replies = await fake.received.filter { $0["method"] == nil }
        #expect(replies.contains { $0["id"]?.int == 7 && $0["result"]?.string == "ok" })
        #expect(replies.contains { $0["id"]?.string == "s" && $0["error"]?["code"]?.int == RPCError.methodNotFoundCode })
        await connection.close()
    }
}

struct RestartPolicyTests {
    @Test func backoffThenGiveUp() {
        var policy = RestartPolicy(maxCrashes: 3, window: 60, baseDelay: 1, maxDelay: 3)
        let now = Date()
        #expect(policy.recordCrash(at: now) == 1)
        #expect(policy.recordCrash(at: now) == 2)
        #expect(policy.recordCrash(at: now) == 3)
        #expect(policy.recordCrash(at: now) == nil)
    }

    @Test func oldCrashesExpire() {
        var policy = RestartPolicy(maxCrashes: 2, window: 10, baseDelay: 1, maxDelay: 10)
        let start = Date()
        _ = policy.recordCrash(at: start)
        _ = policy.recordCrash(at: start)
        #expect(policy.recordCrash(at: start.addingTimeInterval(11)) == 1)
    }
}

struct LSPTypeTests {
    @Test func completionShapes() {
        let list: JSONValue = ["isIncomplete": true, "items": [
            ["label": "print", "kind": 3, "insertText": "print($1)", "insertTextFormat": 2,
             "documentation": ["kind": "markdown", "value": "Prints"]],
            ["label": "x", "textEdit": ["insert": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 1]],
                                        "replace": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 3]],
                                        "newText": "xyz"]],
            ["no-label": true],
        ]]
        let parsed = CompletionItem.list(from: list)
        #expect(parsed.isIncomplete)
        #expect(parsed.items.count == 2)
        #expect(parsed.items[0].isSnippet && parsed.items[0].kind == .function && parsed.items[0].documentation == "Prints")
        #expect(parsed.items[1].insertText == "xyz" && parsed.items[1].textEdit?.range.end.character == 1)
        #expect(CompletionItem.list(from: .null).items.isEmpty)
    }

    @Test func hoverAndLocationShapes() {
        #expect(Markup.markdown(from: ["language": "swift", "value": "let x"]) == "```swift\nlet x\n```")
        #expect(Markup.markdown(from: ["a", ["kind": "plaintext", "value": "b"]]) == "a\n\n---\n\nb")
        let link: JSONValue = ["targetUri": "file:///a.c", "targetSelectionRange": [
            "start": ["line": 1, "character": 2], "end": ["line": 1, "character": 3]]]
        #expect(Location.list(from: [link]).first?.range.start.line == 1)
        #expect(Location.list(from: .null).isEmpty)
    }
}

struct CompletionRankingTests {
    private func items(_ labels: [String]) -> [CompletionItem] {
        labels.enumerated().compactMap { CompletionItem(json: ["label": .string($1)], index: $0) }
    }

    @Test func fuzzyOrderAndFiltering() {
        let ranked = CompletionRanking.rank(items(["console", "constructor", "accountName", "zzz"]), prefix: "cons", memory: nil)
        #expect(ranked.map(\.item.label).prefix(2).contains("console"))
        #expect(!ranked.contains { $0.item.label == "zzz" })
    }

    @Test func memoryPromotesAcceptedItem() {
        let memory = CompletionMemory()
        let list = items(["setValue", "setVisible"])
        let before = CompletionRanking.rank(list, prefix: "set", memory: memory).map(\.item.label)
        memory.record(label: "setVisible", prefix: "set")
        let after = CompletionRanking.rank(list, prefix: "set", memory: memory).map(\.item.label)
        #expect(before.first == "setValue")
        #expect(after.first == "setVisible")
    }

    @Test func documentWordsFallback() {
        let words = CompletionRanking.documentWords(in: "let alpha = beta + alpha; x 12abc", excluding: "be")
            .map(\.label)
        #expect(words == ["alpha", "let", "beta"]) // most frequent first
    }

    @Test func fallbackOffersBuiltinsInAnEmptyFile() {
        let python = LanguageID(rawValue: "python")
        let items = CompletionRanking.documentWords(
            in: "pri", excluding: "pri", builtins: FallbackBuiltins.names(for: python)
        )
        #expect(CompletionRanking.rank(items, prefix: "pri", memory: nil).first?.item.label == "print")
        let afterEquals = CompletionRanking.documentWords(
            in: "i=in", excluding: "in", keywords: ["in", "is"], builtins: FallbackBuiltins.names(for: python),
            valueKeywordsOnly: FallbackBuiltins.nonValueKeywords(for: python)
        )
        #expect(CompletionRanking.rank(afterEquals, prefix: "in", memory: nil).first?.item.label == "int")
    }

    @Test func fallbackOffersForSnippetThatExpands() throws {
        let items = CompletionRanking.documentWords(
            in: "print(1)\nfo", excluding: "fo", keywords: ["for", "from"],
            snippets: FallbackSnippets.templates(for: LanguageID(rawValue: "python"))
        )
        let top = try #require(CompletionRanking.rank(items, prefix: "fo", memory: nil).first?.item)
        #expect(top.label == "for" && top.isSnippet && top.kind == .snippet)
        #expect(items.filter { $0.label == "for" }.count == 1)
        #expect(Snippet.parse(top.insertText).text == "for item in items:\n\t")
    }

    @Test func fallbackAddsKeywordsAfterWordsWithoutDuplicates() {
        let items = CompletionRanking.documentWords(
            in: "return value; value", excluding: "", keywords: ["return", "while"]
        )
        #expect(items.map(\.label) == ["value", "return", "while"])
        #expect(items.last?.kind == .keyword)
        let ranked = CompletionRanking.rank(items, prefix: "wh", memory: nil)
        #expect(ranked.first?.item.label == "while")
    }
}

struct CompletionRankingRegressionTests {
    @Test func clangdLabelsHighlightTheVisibleText() throws {
        let item = try #require(CompletionItem(json: ["label": " printf(const char *, ...)", "filterText": "printf"], index: 0))
        let ranked = CompletionRanking.rank([item], prefix: "pri", memory: nil)
        #expect(ranked.first?.matches == [0, 1, 2])
        #expect(item.displayLabel.hasPrefix("printf"))
    }

    @Test func exactCasePrefixBeatsOtherCase() {
        let items = ["PRId16", "printf", "PRIx8"].enumerated().compactMap {
            CompletionItem(json: ["label": .string($1), "sortText": .string("\($0)")], index: $0)
        }
        #expect(CompletionRanking.rank(items, prefix: "pri", memory: nil).first?.item.label == "printf")
        #expect(CompletionRanking.rank(items, prefix: "PRI", memory: nil).last?.item.label == "printf")
    }
}

@Suite struct ServerRegistryCoverageTests {
    @Test func installableLanguagesHaveRecipes() {
        for id in ["python", "typescript", "javascript", "json", "css", "html", "shellscript", "yaml", "dockerfile", "php"] {
            #expect(ServerRegistry.installRecipe(for: LanguageID(rawValue: id)) != nil, "\(id)")
        }
        #expect(ServerRegistry.installRecipe(for: LanguageID(rawValue: "java")) == nil)
        #expect(ServerRegistry.installHint(for: LanguageID(rawValue: "java")) != nil)
        #expect(ServerRegistry.installHint(for: LanguageID(rawValue: "python"))?.contains("pyright") == true)
    }
}
