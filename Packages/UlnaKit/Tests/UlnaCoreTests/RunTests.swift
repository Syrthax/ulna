import Foundation
import Testing
@testable import UlnaCore

@Suite("Run")
struct RunTests {
    let build = URL(fileURLWithPath: "/tmp/ulna-run")

    func plan(_ path: String, _ language: String) -> RunPlan? {
        RunPlanner.plan(for: URL(fileURLWithPath: path), language: LanguageID(language), buildDirectory: build)
    }

    @Test func commandsPerLanguage() throws {
        let c = try #require(plan("/p/src/main.c", "c"))
        #expect(c.command == "cd '/p/src' && clang -std=c17 -Wall -g 'main.c' -o '/tmp/ulna-run/main' && '/tmp/ulna-run/main'")
        #expect(c.needsCommandLineTools)
        #expect(try #require(plan("/p/Main.java", "java")).command == "cd '/p' && java 'Main.java'")
        #expect(try #require(plan("/p/a.py", "python")).toolchain.kind == .python)
        #expect(try #require(plan("/p/a.ts", "typescript")).toolchain.tools == ["node", "npx"])
        #expect(try #require(plan("/p/s.kts", "kotlin")).command.contains("kotlinc -script"))
        #expect(plan("/p/a.json", "json") == nil)
        #expect(plan("/p/notes.md", "markdown") == nil)
    }

    @Test func quotesAwkwardPaths() throws {
        let run = try #require(plan("/p/it's here/a b.py", "python"))
        #expect(run.command == #"cd '/p/it'\''s here' && python3 'a b.py'"#)
    }

    @Test func diagnosesMissingTools() throws {
        let go = try #require(plan("/p/m.go", "go"))
        let zsh = RunDiagnoser.diagnose(output: "\u{1B}[1mzsh: command not found: go\r\n", plan: go)
        #expect(zsh?.reason == .missing(tool: "go"))
        #expect(zsh?.fixCommand == "brew install go")
        let bash = RunDiagnoser.diagnose(output: "bash: npx: command not found\n", plan: try #require(plan("/p/a.ts", "typescript")))
        #expect(bash?.reason == .missing(tool: "npx"))
        let clt = RunDiagnoser.diagnose(
            output: "xcrun: error: invalid active developer path (/Library/Developer/CommandLineTools)",
            plan: try #require(plan("/p/a.c", "c"))
        )
        #expect(clt?.toolchain.kind == .commandLineTools)
        #expect(clt?.fixCommand == "xcode-select --install")
        let java = RunDiagnoser.diagnose(
            output: "The operation couldn’t be completed. Unable to locate a Java Runtime.",
            plan: try #require(plan("/p/A.java", "java"))
        )
        #expect(java?.reason == .missing(tool: "java"))
    }

    @Test func diagnosesOutdatedTools() throws {
        let java = try #require(plan("/p/Main.java", "java"))
        let old = RunDiagnoser.diagnose(
            output: "Error: Could not find or load main class Main.java\nCaused by: java.lang.ClassNotFoundException: Main.java",
            plan: java
        )
        #expect(old?.reason == .outdated)
        #expect(old?.fixCommand == "brew install --cask temurin")
        let go = RunDiagnoser.diagnose(output: "go: go.mod requires go >= 1.23 (running go 1.21.0)", plan: try #require(plan("/p/m.go", "go")))
        #expect(go?.reason == .outdated)
        #expect(go?.fixCommand == "brew upgrade go")
        let cpp = RunDiagnoser.diagnose(
            output: "error: invalid value 'c++20' in '-std=c++20'", plan: try #require(plan("/p/a.cpp", "cpp"))
        )
        #expect(cpp?.reason == .outdated)
    }

    @Test func ordinaryProgramErrorsAreNotToolchainProblems() throws {
        let c = try #require(plan("/p/a.c", "c"))
        #expect(RunDiagnoser.diagnose(
            output: "a.c:3:5: error: use of undeclared identifier 'x'\n1 error generated.", plan: c
        ) == nil)
        let py = try #require(plan("/p/a.py", "python"))
        #expect(RunDiagnoser.diagnose(
            output: "Traceback (most recent call last):\n  File \"a.py\", line 1\nZeroDivisionError: division by zero", plan: py
        ) == nil)
        let java = try #require(plan("/p/A.java", "java"))
        #expect(RunDiagnoser.diagnose(output: "A.java:3: error: ';' expected\n1 error\nerror: compilation failed", plan: java) == nil)
    }

    @Test func stripsEscapes() {
        #expect(RunDiagnoser.stripANSI("\u{1B}[31mred\u{1B}[0m\r\n\u{1B}]0;title\u{07}ok") == "red\nok")
    }

    @Test func preflightFindsMissingTool() async throws {
        let go = try #require(plan("/p/m.go", "go"))
        let problem = await ToolchainCheck.problem(for: go, path: "/nonexistent")
        #expect(problem?.reason == .missing(tool: "go"))
        let sh = try #require(plan("/p/a.sh", "shellscript"))
        #expect(await ToolchainCheck.problem(for: sh, path: "/bin:/usr/bin") == nil)
    }
}
