import Foundation
import Testing
import UlnaCore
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

    private func makeClient(extensions: URL, messages: LockedBox<[String]>, workspace: URL? = nil, requests: LockedBox<[String]>? = nil) async throws -> (ExtensionHostClient, EventLog, URL)? {
        guard let node = await NodeLocator.locate(), await NodeLocator.majorVersion(of: node) ?? 0 >= NodeLocator.minimumMajorVersion else { return nil }
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-hostdata-\(UUID().uuidString)")
        let client = ExtensionHostClient(
            configuration: HostConfiguration(nodeURL: node, scriptURL: Self.script, extensionsRoot: extensions, dataRoot: data, workspaceFolder: workspace),
            requestHandler: { method, params in
                requests?.mutate { $0.append(method) }
                if method == "editor/applyEdits" { return .success(.bool(true)) }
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

    /// Decorations reach the app with theme colours resolved; code actions and lenses run by id with their live arguments.
    @Test func decorationsCodeActionsAndLenses() async throws {
        let extensions = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-hostext-\(UUID().uuidString)")
        let folder = extensions.appendingPathComponent("ulna-test.decor-1.0.0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["package.json", "extension.js"] {
            try FileManager.default.copyItem(at: Self.root.appendingPathComponent("DecorFixture/\(name)"), to: folder.appendingPathComponent(name))
        }
        defer { try? FileManager.default.removeItem(at: extensions) }
        let messages = LockedBox<[String]>([])
        let requests = LockedBox<[String]>([])
        guard let (client, log, data) = try await makeClient(extensions: extensions, messages: messages, requests: requests) else { return }
        defer { try? FileManager.default.removeItem(at: data) }
        await client.start()
        #expect(await log.wait { if case .extensionStatus("ulna-test.decor", "active", _) = $0 { true } else { false } })

        // The type's style, with a contributed colour that points at another contributed colour, and a built-in one.
        #expect(await log.wait {
            guard case .notification("decorations/type", let p) = $0 else { return false }
            return p["style"]?["backgroundColor"]?.string == "#112233" && p["style"]?["color"]?.string == "#F14C4C"
                && p["style"]?["after"]?["contentText"]?.string == " ← here" && p["style"]?["border"]?.string == "1px solid red"
        })
        let uri = "file:///tmp/decor.txt"
        await client.openDocument(uri: uri, languageId: "plaintext", version: 1, text: "hello world\nsecond line")
        #expect(await log.wait { _ in messages.value.contains("iterated 1") })
        await client.send("editor/state", ["uri": .string(uri), "selections": [["anchor": ["line": 0, "character": 0], "active": ["line": 0, "character": 0]]]])
        #expect(await log.wait {
            guard case .notification("decorations/set", let p) = $0, p["uri"]?.string == uri, let item = p["items"]?.array?.first else { return false }
            return item["range"]?["end"]?["character"]?.int == 5 && item["after"]?["contentText"]?.string == " instance" && item["hover"]?.string == "**why**"
        })

        // Quick fixes: the disabled one is left out; running one applies its edit through the app.
        let range: JSONValue = ["start": ["line": 0, "character": 1], "end": ["line": 0, "character": 1]]
        let actions = await client.call("languages/provideCodeActions", ["uri": .string(uri), "range": range])?["actions"]?.array ?? []
        #expect(actions.map { $0["title"]?.string } == ["Replace (1 diagnostic)"])
        #expect(actions.first?["kind"]?.string == "quickfix")
        let run = await client.call("languages/runCodeAction", ["id": actions.first?["id"] ?? .null])
        #expect(run?["ok"]?.bool == true)
        #expect(requests.value.contains("editor/applyEdits"))

        // Code lenses: resolved, icons stripped, the command gets its original (non-JSON) argument.
        let lenses = await client.call("languages/provideCodeLenses", ["uri": .string(uri)])?["lenses"]?.array ?? []
        #expect(lenses.map { $0["title"]?.string } == ["3 references"])
        #expect(lenses.first?["line"]?.int == 1)
        _ = await client.call("languages/runCodeLens", ["id": lenses.first?["id"] ?? .null])
        #expect(try await client.execute(command: "decor.lensArgument").bool == true)

        // The app's language-server problems are visible to extensions (Error Lens) but never echoed back.
        await client.send("diagnostics/languageServer", ["uri": .string(uri), "diagnostics": [
            ["range": range, "severity": 2, "message": "from clangd", "source": "clangd"],
        ]])
        var seen: [String: [Diagnostic]] = [:]
        for _ in 0..<40 where !seen.values.flatMap({ $0 }).contains(where: { $0.message == "from clangd" }) {
            try await Task.sleep(for: .milliseconds(50))
            seen = await client.bridgeDiagnostics(uri: uri)
        }
        #expect(seen.values.flatMap { $0 }.contains { $0.message == "from clangd" && $0.severity == .warning && $0.source == "clangd" })
        #expect(await !log.wait(timeout: 1) { if case .diagnostics(_, let owner, _) = $0 { owner.contains("ulna-language-servers") } else { false } })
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

    @Test func survivesTwoCrashesInARow() async throws {
        let extensions = try installFixture()
        defer { try? FileManager.default.removeItem(at: extensions) }
        let messages = LockedBox<[String]>([])
        guard let (client, log, data) = try await makeClient(extensions: extensions, messages: messages) else { return }
        defer { try? FileManager.default.removeItem(at: data) }
        await client.start()
        #expect(await log.wait { if case .state(.running) = $0 { true } else { false } })
        await client.openDocument(uri: "file:///tmp/c.txt", languageId: "plaintext", version: 1, text: "abcd")
        for round in 1...2 {
            let pid = await client.processIdentifier
            if let pid { kill(pid, SIGKILL) }
            #expect(await log.waitForCount(round) { if case .state(.restarting) = $0 { true } else { false } })
            #expect(await log.waitForCount(round + 1) { if case .state(.running) = $0 { true } else { false } })
        }
        // No terminal failure, and the document is still known to the new host.
        let failed = await log.events.contains { if case .state(.failed) = $0 { true } else { false } }
        #expect(!failed)
        #expect(await client.hover(uri: "file:///tmp/c.txt", line: 0, character: 1) == ["hover 0:1 hi"])
        await client.shutdown()
    }

    @Test func supportsWebviewsTreesTerminalsAndEdits() async throws {
        let extensions = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-webby-\(UUID().uuidString)")
        let folder = extensions.appendingPathComponent("ulna-test.webby-1.0.0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let workspace = extensions.appendingPathComponent("ws")
        try FileManager.default.createDirectory(at: workspace.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for name in ["a.txt", "sub/b.txt", "c.md"] { try "x".write(to: workspace.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try """
        { "name": "webby", "publisher": "ulna-test", "version": "1.0.0", "main": "./extension.js", "activationEvents": ["onStartupFinished"],
          "contributes": {
            "commands": [{ "command": "webby.panel", "title": "Panel" }, { "command": "webby.find", "title": "Find" }, { "command": "webby.edit", "title": "Edit" },
                         { "command": "webby.term", "title": "Term" }],
            "viewsContainers": { "activitybar": [{ "id": "webby-bar", "title": "Webby", "icon": "icon.svg", "when": "webby.on" },
                                                 { "id": "webby-hidden", "title": "Hidden", "icon": "icon.svg", "when": "webby.on && !webby.on" }] },
            "views": { "webby-bar": [{ "type": "webview", "id": "webby.chat", "name": "Chat" }, { "id": "webby.tree", "name": "Tree" }],
                       "webby-hidden": [{ "id": "webby.hiddenTree", "name": "Nope" }] } } }
        """.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try """
        const vscode = require('vscode');
        exports.activate = async (context) => {
          vscode.window.registerTreeDataProvider('webby.tree', {
            getChildren: (el) => (el ? ['leaf1', 'leaf2'] : ['root1', 'root2']),
            getTreeItem: (el) => { const i = new vscode.TreeItem(el, el.startsWith('root') ? 1 : 0); i.command = { command: 'webby.edit', title: 'x' }; return i; },
          });
          vscode.window.registerWebviewViewProvider('webby.chat', { resolveWebviewView(view) { view.webview.options = { enableScripts: true }; view.webview.html = '<h1>side</h1>'; } });
          context.subscriptions.push(vscode.commands.registerCommand('webby.panel', () => {
            const panel = vscode.window.createWebviewPanel('webby.panel', 'My Panel', vscode.ViewColumn.One, { enableScripts: true });
            panel.webview.html = '<body>panel</body>';
            panel.webview.onDidReceiveMessage((m) => panel.webview.postMessage({ echo: m }));
          }));
          context.subscriptions.push(vscode.commands.registerCommand('webby.find', async () => (await vscode.workspace.findFiles('**/*.txt')).length));
          context.subscriptions.push(vscode.commands.registerCommand('webby.term', () => { const t = vscode.window.createTerminal({ name: 'T1' }); t.sendText('echo hi'); }));
          context.subscriptions.push(vscode.commands.registerCommand('webby.edit', async () => {
            const editor = vscode.window.activeTextEditor; if (!editor) return 'no-editor';
            return await editor.edit((b) => b.insert(new vscode.Position(0, 0), 'hello'));
          }));
          await vscode.commands.executeCommand('setContext', 'webby.on', true);
        };
        """.write(to: folder.appendingPathComponent("extension.js"), atomically: true, encoding: .utf8)

        let requests = LockedBox<[String]>([])
        guard let (client, log, _) = try await makeClient(extensions: extensions, messages: LockedBox([]), workspace: workspace, requests: requests) else { return }
        await client.start()
        // when-clauses: only the container whose condition holds is listed.
        #expect(await log.wait { event in
            if case .notification("views/update", let params) = event {
                let ids = (params["containers"]?.array ?? []).compactMap { $0["id"]?.string }
                return ids == ["webby-bar"]
            }
            return false
        })
        // Sidebar webview and tree providers.
        #expect(await client.call("views/resolve", ["viewType": "webby.chat"]) != nil)
        #expect(await log.wait { if case .notification("webview/html", let p) = $0 { p["html"]?.string == "<h1>side</h1>" } else { false } })
        let roots = await client.call("tree/children", ["viewId": "webby.tree", "element": .null])
        #expect(roots?["items"]?.array?.compactMap { $0["label"]?.string } == ["root1", "root2"])
        #expect(roots?["items"]?[0]?["collapsible"]?.int == 1)
        let handle = roots?["items"]?[0]?["handle"]
        let leaves = await client.call("tree/children", ["viewId": "webby.tree", "element": handle ?? .null])
        #expect(leaves?["items"]?.array?.compactMap { $0["label"]?.string } == ["leaf1", "leaf2"])
        // Panel + message round trip.
        _ = try await client.execute(command: "webby.panel")
        #expect(await log.wait { if case .notification("webview/create", let p) = $0 { p["kind"]?.string == "panel" && p["title"]?.string == "My Panel" } else { false } })
        await client.send("webview/message", ["id": "panel-1", "message": "ping"])
        #expect(await log.wait { if case .notification("webview/postMessage", let p) = $0 { p["message"]?["echo"]?.string == "ping" } else { false } })
        // Globs, terminals, editor edits.
        #expect(try await client.execute(command: "webby.find").int == 2)
        _ = try await client.execute(command: "webby.term")
        #expect(await log.wait { if case .notification("terminal/sendText", let p) = $0 { p["text"]?.string == "echo hi\n" } else { false } })
        #expect(try await client.execute(command: "webby.edit").string == "no-editor")
        await client.openDocument(uri: "file:///tmp/x.txt", languageId: "plaintext", version: 1, text: "abc")
        await client.send("editor/state", ["uri": "file:///tmp/x.txt", "selections": [["anchor": ["line": 0, "character": 0], "active": ["line": 0, "character": 0]]]])
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await client.execute(command: "webby.edit").bool == true)
        #expect(requests.value.contains("editor/applyEdits"))
        await client.shutdown()
    }

    /// Bundled extensions copy `vscode`'s property names once and `import` it as an ES module: both must work
    /// even for names Ulna doesn't implement, and tab groups must be listable (Claude Code waits for them).
    @Test func toleratesBundlersEsModulesAndUnknownApis() async throws {
        let extensions = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-compat-\(UUID().uuidString)")
        for (name, files) in [
            "cjs": ["package.json": #"{"name":"cjs","publisher":"t","version":"1","main":"./e.js","activationEvents":["*"]}"#,
                    "e.js": """
                    var __toESM = (m) => { var o = {}; for (var k of Object.getOwnPropertyNames(m)) o[k] = m[k]; return o; };
                    var vs = __toESM(require("vscode"), 1);
                    class Base extends vs.SomethingBrandNew {}
                    exports.activate = async () => {
                      if (vs.window.tabGroups.all.length === 0) throw new Error('no tab groups');
                      if (!(vs.TabInputText && vs.TabInputNotebookDiff)) throw new Error('missing');
                      vs.window.onDidChangeSomethingNew(() => {}); vs.window.someNewThing.deep.call();
                      new Base();
                    };
                    """],
            "esm": ["package.json": #"{"name":"esm","publisher":"t","version":"1","main":"./e.mjs","activationEvents":["*"]}"#,
                    "e.mjs": """
                    import * as vscode from 'vscode';
                    import { window, LanguageStatusSeverity, TabInputText } from 'vscode';
                    export async function activate() { if (!window || LanguageStatusSeverity.Error !== 2 || !TabInputText || !vscode.Uri) throw new Error('esm broken'); }
                    """],
        ] {
            let folder = extensions.appendingPathComponent("t.\(name)-1")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (file, text) in files { try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8) }
        }
        guard let (client, log, _) = try await makeClient(extensions: extensions, messages: LockedBox([])) else { return }
        await client.start()
        for id in ["t.cjs", "t.esm"] {
            #expect(await log.wait { if case .extensionStatus(id, "active", _) = $0 { true } else { false } }, "\(id) should activate")
        }
        await client.shutdown()
    }

    /// Each check reproduces how a popular extension failed to activate before (named in the message), so a
    /// regression reports which behaviour broke: Node APIs removed after Node 22, bundler key copies, VS Code's
    /// configuration semantics, FileSystemError codes, the storage folder and the quick input controllers.
    @Test func matchesVSCodeBehaviourPopularExtensionsRelyOn() async throws {
        let extensions = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-compat2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: extensions) }
        let folder = extensions.appendingPathComponent("t.compat-1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = #"""
        {"name":"compat","publisher":"t","version":"1","main":"./e.js","activationEvents":["*"],
         "contributes":{"configuration":{"properties":{
           "compat.general.tags":{"type":"array","default":["TODO"]},
           "compat.general.tagGroups":{"type":"object","default":{"FIX":["FIXME"]}},
           "compat.keywords":{"type":"array"},"compat.flag":{"type":"boolean"},"compat.untyped":{}}}}}
        """#
        let code = #"""
        const check = (ok, what) => { if (!ok) throw new Error(what); };
        var __importStar = (m) => { if (m && m.__esModule) return m; var r = {}; for (var k in m) if (k !== 'default' && Object.prototype.hasOwnProperty.call(m, k)) r[k] = m[k]; return r; };
        const code = __importStar(require('vscode'));
        // biome, redhat.java (vscode-languageclient): subclass API classes from a key copy.
        class Item extends code.CallHierarchyItem { constructor(...a) { super(...a); } }
        class Kind extends code.TypeHierarchyItem {}
        exports.activate = async (context) => {
          const vscode = require('vscode'); const fs = require('fs'); const path = require('path');
          const item = new Item(5, 'name', 'detail', vscode.Uri.file('/tmp/x'), new vscode.Range(0, 0, 0, 1), new vscode.Range(0, 0, 0, 1));
          check(item.name === 'name' && item.kind === 5 && new Kind() instanceof code.TypeHierarchyItem, 'CallHierarchyItem/TypeHierarchyItem');
          check(code.DocumentHighlightKind.Write === 2 && code.IndentAction.Indent === 1 && code.TaskGroup.Build.id === 'build', 'enums');
          // rest-client (buffer-equal-constant-time), old npm packages: APIs removed after Node 22.
          const buffer = require('buffer'); const util = require('util'); const crypto = require('crypto');
          check(typeof buffer.SlowBuffer === 'function' && buffer.SlowBuffer.prototype, 'SlowBuffer');
          check(util.isString('a') && !util.isString(1) && util.isFunction(check) && util.isNullOrUndefined(null), 'util.is*');
          check(fs.F_OK === 0 && fs.R_OK === 4, 'fs access constants');
          const enc = crypto.createCipher('aes-256-cbc', 'pw'); const ct = Buffer.concat([enc.update('hello'), enc.final()]);
          const dec = crypto.createDecipher('aes-256-cbc', 'pw'); check(Buffer.concat([dec.update(ct), dec.final()]).toString() === 'hello', 'createCipher');
          check(ct.toString('hex') === 'b16a546c43a802daf936a7ad6642f5ea', 'createCipher matches OpenSSL EVP_BytesToKey: ' + ct.toString('hex'));
          // todo-tree: values readable as properties; todo-highlight: type defaults; markdown-all-in-one: core defaults.
          const general = vscode.workspace.getConfiguration('compat.general');
          check(general.tags[0] === 'TODO' && general.tagGroups.FIX[0] === 'FIXME', 'configuration properties');
          check(vscode.workspace.getConfiguration('compat').general.tags.length === 1, 'nested configuration properties');
          const c = vscode.workspace.getConfiguration('compat');
          check(Array.isArray(c.get('keywords')) && c.get('flag') === false && c.get('untyped') === null, 'type defaults');
          check(c.inspect('nobody.registered') && c.inspect('nobody.registered').globalValue === undefined, 'inspect of unknown key');
          c.get('keywords').push('mutated'); check(c.get('keywords').length === 0, 'defaults are copies');
          check(vscode.workspace.getConfiguration('search').get('exclude')['**/node_modules'] === true, 'search.exclude default');
          check(vscode.workspace.getConfiguration().get('editor.tabSize') === 4, 'editor.tabSize default');
          // ms-python: FileSystemError factories; workspace.fs reports VS Code's codes.
          check(vscode.FileSystemError.FileIsADirectory('x').code === 'FileIsADirectory' && vscode.FileSystemError.FileNotADirectory().code === 'FileNotADirectory', 'FileSystemError factories');
          const missing = await vscode.workspace.fs.stat(vscode.Uri.file('/nonexistent/ulna')).then(() => null, (e) => e);
          check(missing instanceof vscode.FileSystemError && missing.code === 'FileNotFound', 'workspace.fs FileNotFound');
          // Continue: the parent of globalStorageUri exists.
          check(fs.existsSync(path.dirname(context.globalStorageUri.fsPath)), 'storage parent folder');
          check(vscode.workspace.workspaceFile === undefined && vscode.window.activeColorTheme.kind === vscode.ColorThemeKind.Dark, 'workspaceFile / activeColorTheme');
          check(fs.existsSync(path.join(vscode.env.appRoot, 'product.json')), 'env.appRoot');
          // Quick input controllers resolve through the app's quick pick (answered "Second" below).
          const qp = vscode.window.createQuickPick(); qp.items = [{ label: 'First' }, { label: 'Sep', kind: vscode.QuickPickItemKind.Separator }, { label: 'Second' }];
          const accepted = new Promise((resolve) => qp.onDidAccept(() => resolve(qp.selectedItems[0] && qp.selectedItems[0].label)));
          qp.show(); check(await accepted === 'Second', 'createQuickPick');
        };
        """#
        try manifest.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try code.write(to: folder.appendingPathComponent("e.js"), atomically: true, encoding: .utf8)
        guard let node = await NodeLocator.locate(), await NodeLocator.majorVersion(of: node) ?? 0 >= NodeLocator.minimumMajorVersion else { return }
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-hostdata-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: data) }
        let picks = LockedBox<[String]>([])
        let client = ExtensionHostClient(
            configuration: HostConfiguration(nodeURL: node, scriptURL: Self.script, extensionsRoot: extensions, dataRoot: data, workspaceFolder: nil),
            requestHandler: { method, params in
                guard method == "window/showQuickPick" else { return .failure(.methodNotFound(method)) }
                picks.mutate { $0 = (params?["items"]?.array ?? []).compactMap(\.string) }
                return .success(.string("Second"))
            }
        )
        let log = EventLog()
        Task { for await event in client.events { await log.add(event) } }
        await client.start()
        let settled = await log.wait(timeout: 20) {
            if case .extensionStatus("t.compat", let state, _) = $0 { state == "active" || state == "failed" } else { false }
        }
        let failure = await log.events.compactMap { event -> String? in
            if case .extensionStatus("t.compat", "failed", let message) = event { message ?? "failed" } else { nil }
        }.first
        #expect(settled)
        #expect(failure == nil, "compat check failed: \(failure ?? "")")
        #expect(picks.value == ["First", "Second"], "separators are not offered as choices")
        await client.shutdown()
    }

    @Test func nodeLocatorFindsNode() async {
        let node = await NodeLocator.locate()
        if let node { #expect(await NodeLocator.majorVersion(of: node) != nil) }
    }

    @Test func bridgeExposesContextDiagnosticsAndApplyEdit() async throws {
        let extensions = try installFixture()
        defer { try? FileManager.default.removeItem(at: extensions) }
        let requests = LockedBox<[String]>([])
        guard let (client, log, data) = try await makeClient(extensions: extensions, messages: LockedBox([]), requests: requests) else { return }
        defer { try? FileManager.default.removeItem(at: data) }
        await client.start()
        #expect(await log.wait { if case .state(.running) = $0 { true } else { false } })

        let uri = "file:///tmp/bridge_sample.txt"
        await client.openDocument(uri: uri, languageId: "plaintext", version: 1, text: "hello world")
        #expect(await log.wait { if case .diagnostics(_, "fixture", _) = $0 { true } else { false } })
        await client.send("editor/state", [
            "uri": .string(uri),
            "selections": [["anchor": ["line": 0, "character": 0], "active": ["line": 0, "character": 5]]],
        ])
        try await Task.sleep(for: .milliseconds(150))

        let context = await client.bridgeContext()
        #expect(context?.activeFile?.uri == uri)
        #expect(context?.activeFile?.selectedText == "hello")
        #expect(context?.activeFile?.diagnostics.first?.message == "saw 11 chars")

        let diagnostics = await client.bridgeDiagnostics(uri: uri)
        #expect(diagnostics[uri]?.first?.message == "saw 11 chars")

        let edit = WorkspaceEdit(changes: [
            URL(fileURLWithPath: "/tmp/bridge_sample.txt"): [
                TextEdit(range: TextSpan(start: TextPosition(line: 0, character: 0), end: TextPosition(line: 0, character: 5)), newText: "hi"),
            ],
        ])
        let applied = await client.applyWorkspaceEdit(edit)
        #expect(applied)
        #expect(requests.value.contains("editor/applyEdits"))
        await client.shutdown()
    }
}

final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}
