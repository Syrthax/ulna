import Foundation
import Testing
@testable import UlnaCore

@Suite("RunErrorLocator")
struct RunErrorLocatorTests {
    let dir = URL(fileURLWithPath: "/p")

    func locate(_ output: String, run file: String, existing: Set<String>? = nil) -> RunErrorLocation? {
        let runFile = dir.appendingPathComponent(file)
        return RunErrorLocator.locate(output: output, runFile: runFile, directory: dir) { url in
            existing.map { $0.contains(url.path) } ?? (url.path.hasPrefix("/p/") && !url.path.contains("site-packages"))
        }
    }

    @Test func clang() throws {
        let found = try #require(locate("""
        main.c:3:5: warning: unused variable 'y' [-Wunused-variable]
        main.c:4:12: error: use of undeclared identifier 'x'
            return x;
                   ^
        1 error generated.
        """, run: "main.c"))
        #expect(found.file.path == "/p/main.c")
        #expect(found.line == 4)
        #expect(found.column == 12)
        #expect(found.message == "error: use of undeclared identifier 'x'")
    }

    @Test func javaCompileAndRuntime() throws {
        let compile = try #require(locate("main.java:4: error: ';' expected\n        System.out.println(\"x\")\n1 error\nerror: compilation failed", run: "main.java"))
        #expect(compile.line == 4)
        #expect(compile.message == "error: ';' expected")
        let runtime = try #require(locate("""
        Exception in thread "main" java.lang.ArithmeticException: / by zero
        \tat main.divide(main.java:9)
        \tat main.main(main.java:4)
        """, run: "main.java"))
        #expect(runtime.line == 9)
        #expect(runtime.message == "java.lang.ArithmeticException: / by zero")
    }

    @Test func pythonTracebackPrefersRunFile() throws {
        let found = try #require(locate("""
        Traceback (most recent call last):
          File "/p/ask.py", line 7, in <module>
            main()
          File "/p/ask.py", line 4, in main
            print(1 / 0)
                  ~~^~~
        ZeroDivisionError: division by zero
        """, run: "ask.py"))
        #expect(found.line == 4)
        #expect(found.message == "ZeroDivisionError: division by zero")
        let syntax = try #require(locate("""
          File "/p/ask.py", line 2
            print("hi"
                 ^
        SyntaxError: '(' was never closed
        """, run: "ask.py"))
        #expect(syntax.line == 2)
        #expect(syntax.message == "SyntaxError: '(' was never closed")
    }

    @Test func pythonFrameInLibraryLosesToUserFile() throws {
        let found = try #require(locate("""
        Traceback (most recent call last):
          File "/p/app.py", line 3, in <module>
            json.loads("{")
          File "/usr/lib/python3/json/__init__.py", line 346, in loads
        json.decoder.JSONDecodeError: Expecting property name: line 1 column 2 (char 1)
        """, run: "app.py"))
        #expect(found.file.path == "/p/app.py")
        #expect(found.line == 3)
    }

    @Test func node() throws {
        let found = try #require(locate("""
        /p/index.js:3
        console.log(x);
                    ^

        ReferenceError: x is not defined
            at Object.<anonymous> (/p/index.js:3:13)
            at Module._compile (node:internal/modules/cjs/loader:1554:14)
        """, run: "index.js"))
        #expect(found.line == 3)
        #expect(found.message == "ReferenceError: x is not defined")
    }

    @Test func rustGoRubyShellCsharpPhp() throws {
        let rust = try #require(locate("error[E0425]: cannot find value `x` in this scope\n --> main.rs:2:20\n  |", run: "main.rs"))
        #expect(rust.line == 2 && rust.column == 20)
        #expect(rust.message.hasPrefix("error[E0425]"))
        let go = try #require(locate("# command-line-arguments\n./main.go:6:2: undefined: fmtx", run: "main.go"))
        #expect(go.line == 6 && go.message == "undefined: fmtx")
        let ruby = try #require(locate("app.rb:3:in 'greet': undefined local variable or method 'nme' (NameError)", run: "app.rb"))
        #expect(ruby.line == 3)
        let shell = try #require(locate("build.sh: line 2: go: command not found", run: "build.sh"))
        #expect(shell.line == 2 && shell.message == "go: command not found")
        let csharp = try #require(locate("/p/Program.cs(3,5): error CS0103: The name 'x' does not exist", run: "Program.cs"))
        #expect(csharp.line == 3 && csharp.column == 5)
        let php = try #require(locate("PHP Parse error:  syntax error, unexpected end of file in /p/a.php on line 7", run: "a.php"))
        #expect(php.line == 7)
    }

    @Test func nothingWhenNoLocationOrFileMissing() {
        #expect(locate("Segmentation fault: 11", run: "main.c") == nil)
        #expect(locate("ghost.c:3:1: error: nope", run: "main.c", existing: []) == nil)
        #expect(locate("Hi Ada\nBye", run: "ask.py") == nil)
    }
}
