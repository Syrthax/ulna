import Foundation
import Testing
@testable import UlnaCore

struct TaskScannerTests {
    @Test func npmScriptsKeepOrderAndUseTheLockfilesRunner() {
        let json = #"{ "name": "x", "scripts": { "dev": "vite", "build": "vite build", "test:unit": "vitest" } }"#
        let tasks = TaskScanner.npmScripts(json, runner: "pnpm")
        #expect(tasks.map(\.command) == ["pnpm dev", "pnpm build", "pnpm test:unit"])
        #expect(tasks.first { $0.isBuild }?.name == "pnpm build")
        #expect(TaskScanner.npmScripts(json, runner: "npm").first?.command == "npm run dev")
    }

    @Test func makeTargetsSkipVariablesPatternsAndSpecials() {
        let makefile = """
        CC := clang
        FLAGS = -O2
        .PHONY: all clean
        all: main
        main: main.o util.o
        \t$(CC) -o main main.o util.o
        %.o: %.c
        \t$(CC) -c $<
        clean:
        \trm -f *.o main
        # comment: no
        """
        let tasks = TaskScanner.makeTargets(makefile)
        #expect(tasks.map(\.name) == ["make all", "make main", "make clean"])
        #expect(tasks.first?.isBuild == true)
    }

    @Test func vscodeTasksWithCommentsTrailingCommasAndDefaultBuild() {
        let json = """
        {
          // VS Code writes comments
          "version": "2.0.0",
          "tasks": [
            { "label": "lint", "type": "shell", "command": "eslint", "args": ["src", "--fix"], },
            /* the build */
            { "label": "compile", "type": "shell", "command": "tsc", "args": ["-p", "tsconfig.json"],
              "group": { "kind": "build", "isDefault": true } },
            { "label": "url", "command": "echo", "args": ["http://x//y"] },
          ],
        }
        """
        let tasks = TaskScanner.vscodeTasks(json)
        #expect(tasks.map(\.name) == ["compile", "lint", "url"])
        #expect(tasks[0].command == "tsc -p tsconfig.json" && tasks[0].isBuild)
        #expect(tasks[1].command == "eslint src --fix")
        #expect(tasks[2].command == "echo http://x//y")
    }

    @Test func scansAFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-tasks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try #"{"scripts":{"build":"tsc"}}"#.write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: root.appendingPathComponent("yarn.lock"), atomically: true, encoding: .utf8)
        try "[package]\nname = \"x\"\n".write(to: root.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        let tasks = TaskScanner.tasks(in: root)
        #expect(tasks.map(\.command).contains("yarn build"))
        #expect(tasks.map(\.command).contains("cargo test"))
        #expect(TaskScanner.buildTask(in: tasks)?.command == "yarn build")
    }

    @Test func quotingOnlyWhenNeeded() {
        #expect(RunPlanner.quoteIfNeeded("test:unit") == "test:unit")
        #expect(RunPlanner.quoteIfNeeded("my script") == "'my script'")
        #expect(RunPlanner.quoteIfNeeded("$(rm)") == "'$(rm)'")
    }
}
