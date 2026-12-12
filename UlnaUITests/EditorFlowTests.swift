import XCTest

/// Real-window tests: these drive the actual app, because unit tests alone once passed while the editor was broken.
final class EditorFlowTests: XCTestCase {
    private var fixture: URL!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        fixture = FileManager.default.temporaryDirectory.appendingPathComponent("UlnaFixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fixture.appendingPathComponent("src"), withIntermediateDirectories: true)
        try "struct Greeter {\n    func hello() -> String {\n        \"hi\"\n    }\n}\n"
            .write(to: fixture.appendingPathComponent("src/Greeter.swift"), atomically: true, encoding: .utf8)
        try "# Fixture\n".write(to: fixture.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "{ \"a\": 1 }\n".write(to: fixture.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        app?.terminate()
        try? FileManager.default.removeItem(at: fixture)
    }

    private func launch(openFile: String? = nil) {
        app = XCUIApplication()
        app.launchArguments = ["-UlnaOpenFolder", fixture.path, "-ApplePersistenceIgnoreState", "YES"]
        if let openFile { app.launchArguments += ["-UlnaOpenFile", fixture.appendingPathComponent(openFile).path] }
        app.launch()
    }

    private func snapshot(_ name: String) {
        let shot = app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ULNA_SNAPSHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testTypeEditAndSave() throws {
        launch(openFile: "src/Greeter.swift")
        let editor = app.textViews["editor.textView"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        snapshot("01-editor-open")

        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command) // end of document
        editor.typeText("// edited by test\n")
        XCTAssertTrue(app.descendants(matching: .any)["tab.Greeter.swift"].waitForExistence(timeout: 2))
        snapshot("02-editor-dirty")

        app.typeKey("s", modifierFlags: .command)
        let saved = try String(contentsOf: fixture.appendingPathComponent("src/Greeter.swift"), encoding: .utf8)
        XCTAssertTrue(saved.contains("// edited by test"), "File on disk: \(saved)")
    }

    func testQuickOpenOpensFile() {
        launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        snapshot("03-empty-workspace")
        app.typeKey("p", modifierFlags: .command)
        let field = app.textFields["palette.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("grt")
        sleep(1)
        snapshot("04-quick-open")
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.textViews["editor.textView"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["tab.Greeter.swift"].exists)
    }

    func testCommandPaletteAndGoToLine() {
        launch(openFile: "src/Greeter.swift")
        XCTAssertTrue(app.textViews["editor.textView"].waitForExistence(timeout: 10))
        app.typeKey("p", modifierFlags: [.command, .shift])
        let field = app.textFields["palette.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        sleep(1)
        snapshot("05-command-palette")
        field.typeKey(.escape, modifierFlags: [])
        app.typeKey("g", modifierFlags: .control)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("3\r")
        let cursor = app.staticTexts["status.cursor"]
        XCTAssertTrue(cursor.waitForExistence(timeout: 3))
        XCTAssertEqual(cursor.value as? String ?? cursor.label, "Ln 3, Col 1")
    }
}
