import Foundation
import Testing
@testable import UlnaCore
@testable import UlnaLSP

// MARK: - Parsing

struct FeatureParsingTests {
    private func json(_ text: String) -> JSONValue { JSONValue.decode(Data(text.utf8))! }

    @Test func workspaceEditFromChangesAndDocumentChanges() throws {
        let changes = try #require(WorkspaceEdit(json: json("""
        {"changes": {"file:///b.swift": [{"range": {"start": {"line":0,"character":0}, "end": {"line":0,"character":1}}, "newText": "x"}],
                     "file:///a.swift": [{"range": {"start": {"line":1,"character":0}, "end": {"line":1,"character":3}}, "newText": "y"}]}}
        """)))
        #expect(changes.editCount == 2)
        #expect(changes.order.map(\.lastPathComponent) == ["a.swift", "b.swift"])

        let documentChanges = try #require(WorkspaceEdit(json: json("""
        {"documentChanges": [
          {"textDocument": {"uri": "file:///a.swift", "version": 1},
           "edits": [{"range": {"start": {"line":0,"character":0}, "end": {"line":0,"character":0}}, "newText": "z"}]},
          {"kind": "rename", "oldUri": "file:///a.swift", "newUri": "file:///c.swift"}
        ]}
        """)))
        #expect(documentChanges.editCount == 1)
        #expect(documentChanges.skippedOperations == 1)
        #expect(WorkspaceEdit(json: .null) == nil)
    }

    @Test func signatureHelpLocatesParameters() throws {
        let help = try #require(SignatureHelp(json: json("""
        {"signatures": [{"label": "add(a: Int, b: Int) -> Int",
                          "documentation": {"kind": "markdown", "value": "Adds."},
                          "parameters": [{"label": "a: Int"}, {"label": [12, 18], "documentation": "second"}]}],
         "activeSignature": 0, "activeParameter": 1}
        """)))
        let signature = try #require(help.active)
        #expect(signature.parameters[0] == NSRange(location: 4, length: 6))
        #expect(help.activeParameterRange == NSRange(location: 12, length: 6))
        #expect((signature.label as NSString).substring(with: help.activeParameterRange!) == "b: Int")
        #expect(SignatureHelp(json: json(#"{"signatures": []}"#)) == nil)
    }

    @Test func codeActionsAcceptActionsAndBareCommands() {
        let actions = CodeAction.list(from: json("""
        [{"title": "Add import", "kind": "quickfix", "isPreferred": true,
          "edit": {"changes": {"file:///a.swift": []}}},
         {"title": "Run fix", "command": "fix.all", "arguments": [1, 2]},
         {"title": "Lazy", "kind": "refactor.extract", "command": {"title": "x", "command": "do", "arguments": []}},
         {"nonsense": true}]
        """))
        #expect(actions.count == 3)
        #expect(actions[0].isQuickFix && actions[0].isPreferred && actions[0].edit != nil)
        #expect(actions[1].command?.command == "fix.all" && actions[1].command?.arguments.count == 2)
        #expect(actions[2].command?.command == "do")
    }

    @Test func documentSymbolsFlattenHierarchyAndInformation() {
        let url = URL(fileURLWithPath: "/tmp/a.swift")
        let hierarchical = SymbolParser.documentSymbols(from: json("""
        [{"name": "Foo", "kind": 5, "range": {"start": {"line":0,"character":0}, "end": {"line":9,"character":0}},
          "selectionRange": {"start": {"line":0,"character":6}, "end": {"line":0,"character":9}},
          "children": [{"name": "bar", "kind": 6, "range": {"start": {"line":1,"character":0}, "end": {"line":2,"character":0}},
                         "selectionRange": {"start": {"line":1,"character":7}, "end": {"line":1,"character":10}}}]}]
        """), in: url)
        #expect(hierarchical.map(\.name) == ["Foo", "bar"])
        #expect(hierarchical[1].container == "Foo" && hierarchical[1].depth == 1)
        #expect(hierarchical[0].position == TextPosition(line: 0, character: 6))

        let flat = SymbolParser.documentSymbols(from: json("""
        [{"name": "baz", "kind": 12, "containerName": "Foo",
          "location": {"uri": "file:///tmp/a.swift", "range": {"start": {"line":4,"character":2}, "end": {"line":4,"character":5}}}}]
        """), in: url)
        #expect(flat.first?.kind == .function && flat.first?.position.line == 4)
    }

    @Test func renameTargetShapes() {
        #expect(RenameTarget(json: json(#"{"range": {"start": {"line":1,"character":2}, "end": {"line":1,"character":5}}, "placeholder": "foo"}"#))?.placeholder == "foo")
        #expect(RenameTarget(json: json(#"{"start": {"line":1,"character":2}, "end": {"line":1,"character":5}}"#))?.range != nil)
        #expect(RenameTarget(json: json(#"{"defaultBehavior": true}"#)) != nil)
        #expect(RenameTarget(json: .null) == nil)
    }

    @Test func diagnosticRoundTripsCodeAsNumberWhenNumeric() {
        let diagnostic = Diagnostic(
            range: TextSpan(start: TextPosition(line: 1, character: 1), end: TextPosition(line: 1, character: 4)),
            severity: .warning, message: "m", source: "s", code: "2304"
        )
        #expect(diagnostic.json["code"]?.int == 2304)
        #expect(Diagnostic(json: diagnostic.json) == diagnostic)
    }
}

// MARK: - A scripted server process

/// A tiny language server in Python: enough to exercise every request end to end through the real transport,
/// including a server-initiated `workspace/applyEdit`.
private let fakeServerSource = #"""
import sys, json
watched = 0
def read():
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line: return None
        line = line.decode().strip()
        if line == "": break
        k, v = line.split(":", 1); headers[k.lower()] = v.strip()
    return json.loads(sys.stdin.buffer.read(int(headers["content-length"])))
def send(o):
    b = json.dumps(o).encode()
    sys.stdout.buffer.write(b"Content-Length: %d\r\n\r\n" % len(b) + b); sys.stdout.buffer.flush()
def rng(l, c, l2, c2): return {"start": {"line": l, "character": c}, "end": {"line": l2, "character": c2}}
URI = "file:///tmp/fake/a.txt"
while True:
    m = read()
    if m is None: break
    method = m.get("method"); mid = m.get("id"); p = m.get("params", {})
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"capabilities": {
            "textDocumentSync": 1, "referencesProvider": True, "renameProvider": {"prepareProvider": True},
            "signatureHelpProvider": {"triggerCharacters": ["(", ","]}, "codeActionProvider": True,
            "documentFormattingProvider": True, "documentSymbolProvider": True, "workspaceSymbolProvider": True,
            "implementationProvider": True}}})
    elif method == "workspace/didChangeWatchedFiles":
        watched += len(p["changes"])
    elif method == "textDocument/references":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"uri": URI, "range": rng(1, 0, 1, 3)}, {"uri": URI, "range": rng(4, 2, 4, 5)}]})
    elif method == "textDocument/implementation":
        send({"jsonrpc": "2.0", "id": mid, "result": {"targetUri": URI, "targetRange": rng(0, 0, 3, 0), "targetSelectionRange": rng(2, 4, 2, 9)}})
    elif method == "textDocument/prepareRename":
        send({"jsonrpc": "2.0", "id": mid, "result": {"range": rng(1, 0, 1, 3), "placeholder": "foo"}})
    elif method == "textDocument/rename":
        send({"jsonrpc": "2.0", "id": mid, "result": {"changes": {URI: [{"range": rng(1, 0, 1, 3), "newText": p["newName"]}]}}})
    elif method == "textDocument/signatureHelp":
        send({"jsonrpc": "2.0", "id": mid, "result": {"signatures": [{"label": "f(a, b)", "parameters": [{"label": "a"}, {"label": "b"}]}], "activeParameter": 1}})
    elif method == "textDocument/codeAction":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"title": "Fix it", "kind": "quickfix", "command": {"title": "Fix it", "command": "fix", "arguments": [7]}}]})
    elif method == "workspace/executeCommand":
        send({"jsonrpc": "2.0", "id": 900, "method": "workspace/applyEdit", "params": {"edit": {"changes": {URI: [{"range": rng(0, 0, 0, 0), "newText": "// fixed\n"}]}}}})
        send({"jsonrpc": "2.0", "id": mid, "result": None})
    elif method == "textDocument/formatting":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"range": rng(0, 0, 0, 1), "newText": "X"}]})
    elif method == "textDocument/documentSymbol":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"name": "Thing", "kind": 5, "range": rng(0, 0, 5, 0), "selectionRange": rng(0, 6, 0, 11)}]})
    elif method == "workspace/symbol":
        send({"jsonrpc": "2.0", "id": mid, "result": [{"name": p["query"] + "#" + str(watched), "kind": 12, "location": {"uri": URI, "range": rng(3, 0, 3, 4)}}]})
    elif method == "shutdown":
        send({"jsonrpc": "2.0", "id": mid, "result": None})
    elif method == "exit":
        break
    elif mid is not None and method is not None:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "nope"}})
"""#

private actor EditBox {
    var edits: [WorkspaceEdit] = []
    func add(_ edit: WorkspaceEdit) { edits.append(edit) }
}

@Suite(.serialized)
struct FakeServerFeatureTests {
    private func makeServer() throws -> (LanguageServer, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-fake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("server.py")
        try fakeServerSource.write(to: script, atomically: true, encoding: .utf8)
        let config = ServerConfig(
            id: "fake", name: "Fake", languages: [LanguageID("plaintext")],
            executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-I", script.path]
        )
        return (LanguageServer(config: config, root: root, environment: ProcessInfo.processInfo.environment), root)
    }

    @Test(.timeLimit(.minutes(1)))
    func everyFeatureRoundTrips() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { return }
        let (server, root) = try makeServer()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = URL(string: "file:///tmp/fake/a.txt")!
        let box = EditBox()
        await server.setApplyEditHandler { edit in
            await box.add(edit)
            return true
        }
        await server.start()
        #expect(await server.state == .running)
        await server.open(file, languageID: LanguageID("plaintext"), version: 1, text: "class Thing\nfoo bar\n")

        // Capability gating.
        #expect(await server.supports("referencesProvider"))
        #expect(await server.supports("renameProvider"))
        #expect(await !server.supports("declarationProvider"))
        #expect(await server.declaration(file, at: TextPosition(line: 0, character: 0)).isEmpty)
        #expect(await server.signatureTriggerCharacters == ["(", ","])

        let refs = await server.references(file, at: TextPosition(line: 1, character: 1))
        #expect(refs.map(\.range.start.line) == [1, 4])

        let impls = await server.implementation(file, at: TextPosition(line: 0, character: 0))
        #expect(impls.first?.range.start == TextPosition(line: 2, character: 4)) // LocationLink → selection range

        let target = await server.prepareRename(file, at: TextPosition(line: 1, character: 1))
        #expect(target?.placeholder == "foo")
        let edit = try #require(await server.rename(file, at: TextPosition(line: 1, character: 1), to: "baz"))
        #expect(edit.changes[file.standardizedFileURL]?.first?.newText == "baz")

        let help = try #require(await server.signatureHelp(file, at: TextPosition(line: 1, character: 4),
                                                         triggerCharacter: "(", isRetrigger: false))
        #expect(help.activeParameterRange == NSRange(location: 5, length: 1))

        // A code action that runs a command; the server answers with a workspace/applyEdit request.
        let actions = await server.codeActions(file, range: TextSpan(start: TextPosition(line: 0, character: 0),
                                                                    end: TextPosition(line: 0, character: 1)), diagnostics: [])
        let action = try #require(actions.first)
        #expect(action.isQuickFix)
        let command = try #require(action.command)
        #expect(await server.execute(command))
        let applied = await box.edits
        #expect(applied.count == 1 && applied[0].editCount == 1)

        let formatted = try #require(await server.formatting(file, tabSize: 4, insertSpaces: true))
        #expect(formatted.first?.newText == "X")

        let symbols = await server.documentSymbols(file)
        #expect(symbols.first?.name == "Thing" && symbols.first?.kind == .class)

        await server.filesChanged([(file, 2), (file, 3)])
        let workspaceSymbols = await server.workspaceSymbols(matching: "q")
        #expect(workspaceSymbols.first?.name == "q#2")

        await server.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func unsupportedServerAnswersEmptyInsteadOfFailing() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") else { return }
        let (server, root) = try makeServer()
        defer { try? FileManager.default.removeItem(at: root) }
        // Never started: every request degrades to an empty answer.
        let file = URL(string: "file:///tmp/fake/a.txt")!
        #expect(await server.references(file, at: TextPosition(line: 0, character: 0)).isEmpty)
        #expect(await server.rename(file, at: TextPosition(line: 0, character: 0), to: "x") == nil)
        #expect(await server.formatting(file, tabSize: 4, insertSpaces: true) == nil)
        #expect(await server.documentSymbols(file).isEmpty)
    }
}

@Suite struct ProblemListTests {
    private func diagnostic(_ line: Int, _ severity: DiagnosticSeverity, _ message: String, source: String? = nil) -> Diagnostic {
        Diagnostic(
            range: TextSpan(start: TextPosition(line: line, character: 2), end: TextPosition(line: line, character: 5)),
            severity: severity, message: message, source: source
        )
    }

    private var sample: [URL: [Diagnostic]] {
        [
            URL(fileURLWithPath: "/p/b.swift"): [diagnostic(9, .warning, "unused variable"), diagnostic(1, .error, "missing return", source: "swiftc")],
            URL(fileURLWithPath: "/p/a.swift"): [diagnostic(3, .error, "undeclared"), diagnostic(0, .hint, "unnecessary import")],
        ]
    }

    @Test func collectSortsAndDropsHints() {
        let problems = ProblemList.collect(sample)
        #expect(problems.map(\.diagnostic.message) == ["undeclared", "missing return", "unused variable"])
        #expect(problems.map(\.url.lastPathComponent) == ["a.swift", "b.swift", "b.swift"])
    }

    @Test func filtersBySeverityFileAndText() {
        let problems = ProblemList.collect(sample)
        #expect(ProblemList.filter(problems, severities: [.error]).count == 2)
        #expect(ProblemList.filter(problems, file: URL(fileURLWithPath: "/p/b.swift")).count == 2)
        #expect(ProblemList.filter(problems, query: "SWIFTC").map(\.diagnostic.message) == ["missing return"])
        #expect(ProblemList.filter(problems, query: "a.swift").count == 1)
        #expect(ProblemList.filter(problems, query: "  ").count == 3)
    }

    @Test func countsAndSpeech() {
        let problems = ProblemList.collect(sample)
        let counts = ProblemList.counts(problems)
        #expect(counts.errors == 2 && counts.warnings == 1 && counts.total == 3)
        #expect(ProblemList.spoken(problems[0]) == "Error: undeclared. a.swift, line 4, column 3")
    }

    @Test func identicalProblemsInDifferentFilesGetDistinctIds() {
        let one = Problem(url: URL(fileURLWithPath: "/a"), diagnostic: diagnostic(1, .error, "x"))
        let two = Problem(url: URL(fileURLWithPath: "/b"), diagnostic: diagnostic(1, .error, "x"))
        #expect(one.id != two.id)
    }
}
