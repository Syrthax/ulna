import Foundation
import Testing
@testable import UlnaCore

@Suite struct TestDiscoveryTests {
    @Test func swiftListingAndResults() {
        let listed = TestDiscovery.parseList(.swift, output: """
        Building for debugging...
        UlnaCoreTests.CoreTests/detectsLanguages()
        UlnaCoreTests.LegacyTests/testAddition
        """)
        #expect(listed.map(\.label) == ["detectsLanguages()", "testAddition"])
        #expect(listed.first?.group == "UlnaCoreTests.CoreTests")
        let output = """
        ✔ Test detectsLanguages() passed after 0.001 seconds.
        Test Case '-[UlnaCoreTests.LegacyTests testAddition]' failed (0.002 seconds).
        """
        let results = TestDiscovery.parseResults(.swift, output: output, tests: listed)
        #expect(results["UlnaCoreTests.CoreTests/detectsLanguages()"] == .passed)
        #expect(results["UlnaCoreTests.LegacyTests/testAddition"] == .failed)
        let command = TestDiscovery.runCommand(.swift, tests: [listed[0]])
        #expect(command.arguments.prefix(2) == ["test", "--filter"])
        let filter = try? NSRegularExpression(pattern: command.arguments.last ?? "")
        let id = "UlnaCoreTests.CoreTests/detectsLanguages()"
        #expect(filter?.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) != nil)
    }

    @Test func pytestListingAndResults() {
        let listed = TestDiscovery.parseList(.pytest, output: """
        tests/test_app.py::test_ok
        tests/test_app.py::TestThing::test_bad

        2 tests collected in 0.01s
        """)
        #expect(listed.map(\.label) == ["test_ok", "TestThing::test_bad"])
        #expect(listed.map(\.file) == ["tests/test_app.py", "tests/test_app.py"])
        let output = """
        ======== short test summary info ========
        PASSED tests/test_app.py::test_ok
        FAILED tests/test_app.py::TestThing::test_bad - assert 1 == 2
        """
        let results = TestDiscovery.parseResults(.pytest, output: output, tests: listed)
        #expect(results == ["tests/test_app.py::test_ok": .passed, "tests/test_app.py::TestThing::test_bad": .failed])
    }

    @Test func goListingAndResults() {
        let listed = TestDiscovery.parseList(.go, output: "TestAdd\nTestSub\nok  \texample.com/calc\t0.2s\n?   \texample.com/empty\t[no test files]\n")
        #expect(listed.map(\.id) == ["example.com/calc TestAdd", "example.com/calc TestSub"])
        let results = TestDiscovery.parseResults(.go, output: "=== RUN   TestAdd\n--- PASS: TestAdd (0.00s)\n--- FAIL: TestSub (0.00s)\n", tests: listed)
        #expect(results == ["example.com/calc TestAdd": .passed, "example.com/calc TestSub": .failed])
        #expect(TestDiscovery.runCommand(.go, tests: listed).arguments == ["test", "-v", "-run", "^(TestAdd|TestSub)$", "example.com/calc"])
    }

    @Test func cargoListingAndResults() {
        let listed = TestDiscovery.parseList(.cargo, output: "tests::adds: test\ntests::nested::subs: test\nbench: benchmark\n\n2 tests, 0 benchmarks\n")
        #expect(listed.map(\.group) == ["tests", "tests::nested"])
        let results = TestDiscovery.parseResults(.cargo, output: "test tests::adds ... ok\ntest tests::nested::subs ... FAILED\n", tests: listed)
        #expect(results == ["tests::adds": .passed, "tests::nested::subs": .failed])
    }

    @Test func javaScriptScanAndResults() {
        let items = TestDiscovery.javaScriptTests("""
        describe('math', () => {
          it('adds numbers', () => {});
          test.skip("subtracts", () => {});
          // it('not a test')
        });
        """, file: "src/math.test.ts")
        #expect(items.map(\.label) == ["adds numbers", "subtracts"])
        #expect(items.map(\.line) == [2, 3])
        let vitest = TestDiscovery.parseResults(.vitest, output: " ✓ src/math.test.ts > math > adds numbers 2ms\n × src/math.test.ts > math > subtracts 1ms\n", tests: items)
        #expect(vitest.values.sorted { $0.rawValue < $1.rawValue } == [.failed, .passed])
        let jest = TestDiscovery.parseResults(.jest, output: "    ✓ adds numbers (3 ms)\n    ✕ subtracts (1 ms)\n", tests: items)
        #expect(jest[items[0].id] == .passed)
        #expect(jest[items[1].id] == .failed)
    }

    @Test func detectsFrameworks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("tests"), withIntermediateDirectories: true)
        try "".write(to: root.appendingPathComponent("tests/test_x.py"), atomically: true, encoding: .utf8)
        try #"{"devDependencies":{"vitest":"1"}}"#.write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        #expect(TestDiscovery.frameworks(in: root) == [.pytest, .vitest])
    }
}
