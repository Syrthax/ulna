import XCTest

/// The README's lesson: unit tests passed while the real editor never showed the popup. These type into the real window.
final class CompletionFlowTests: XCTestCase {
    private var fixture: URL!
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        fixture = FileManager.default.temporaryDirectory.appendingPathComponent("UlnaCompletion-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        try "struct point { int xcoord; int ycoord; };\nint main(void) {\n  struct point p;\n  \n}\n"
            .write(to: fixture.appendingPathComponent("main.c"), atomically: true, encoding: .utf8)
        try "alphabet alphanumeric beta\n\n"
            .write(to: fixture.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        app?.terminate()
        try? FileManager.default.removeItem(at: fixture)
    }

    private func launch(_ file: String) -> XCUIElement {
        app = XCUIApplication()
        app.launchArguments = ["-UlnaOpenFolder", fixture.path, "-UlnaOpenFile", fixture.appendingPathComponent(file).path,
                               "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        let editor = app.textViews["editor.textView"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.click()
        return editor
    }

    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["ULNA_SNAPSHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testLanguageServerCompletionAfterDot() throws {
        let editor = launch("main.c")
        // Line 4 (index 3) is the empty line inside main: go there and type `p.`.
        app.typeKey("g", modifierFlags: .control)
        app.textFields["palette.field"].typeText("4\r")
        editor.typeText("  p.")
        let popup = app.descendants(matching: .any)["completion.popup"]
        XCTAssertTrue(popup.waitForExistence(timeout: 10), "suggestion popup never appeared")
        snapshot("10-completion-clangd")
        editor.typeText("y")
        editor.typeKey(.return, modifierFlags: [])
        let value = editor.value as? String ?? ""
        XCTAssertTrue(value.contains("p.ycoord"), "editor text: \(value)")
    }

    func testDocumentWordFallbackAndEscape() {
        let editor = launch("notes.txt")
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("alp")
        let popup = app.descendants(matching: .any)["completion.popup"]
        XCTAssertTrue(popup.waitForExistence(timeout: 5))
        snapshot("11-completion-words")
        editor.typeKey(.escape, modifierFlags: [])
        XCTAssertFalse(popup.waitForExistence(timeout: 1) && popup.isHittable)
        editor.typeKey(.space, modifierFlags: .control)
        XCTAssertTrue(popup.waitForExistence(timeout: 5))
        editor.typeKey(.downArrow, modifierFlags: [])
        editor.typeKey(.tab, modifierFlags: [])
        let value = editor.value as? String ?? ""
        XCTAssertTrue(value.hasSuffix("alphanumeric") || value.hasSuffix("alphabet"), "editor text: \(value)")
    }
}
