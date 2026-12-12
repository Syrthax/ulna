import Foundation

/// Where a failed run says the error is: file, 1-based line (and column when given), and the message.
public struct RunErrorLocation: Sendable, Equatable {
    public var file: URL
    public var line: Int
    public var column: Int?
    public var message: String

    public init(file: URL, line: Int, column: Int? = nil, message: String) {
        self.file = file
        self.line = line
        self.column = column
        self.message = message
    }
}

/// Finds the first error location in a failed run's output, for the formats compilers and interpreters print:
/// `file:line:col: error: msg` (clang, swiftc, go, kotlinc, dart), `File.java:3: error:`, rustc's `--> file:l:c`,
/// Python tracebacks, Node stack traces, Ruby, PHP, C#, Lua and shell errors.
///
/// Only locations in files that exist are reported (relative paths resolve against `directory`), and those in the
/// file that was run are preferred, so a frame deep inside a library doesn't win over the user's own line.
public enum RunErrorLocator {
    public static func locate(
        output: String, runFile: URL, directory: URL,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> RunErrorLocation? {
        let lines = RunDiagnoser.stripANSI(output).split(whereSeparator: \.isNewline).map(String.init)
        let candidates = pythonTraceback(lines) + javaStack(lines) + nodeStack(lines) + rustcArrow(lines) + lineFormats(lines)
        let resolved = candidates.compactMap { candidate -> RunErrorLocation? in
            guard candidate.line > 0 else { return nil }
            let url = resolve(candidate.path, in: directory)
            guard fileExists(url) else { return nil }
            return RunErrorLocation(
                file: url, line: candidate.line, column: candidate.column,
                message: candidate.message.trimmingCharacters(in: .whitespaces)
            )
        }
        let target = runFile.standardizedFileURL.resolvingSymlinksInPath().path
        return resolved.first { $0.file.resolvingSymlinksInPath().path == target } ?? resolved.first
    }

    struct Candidate {
        var path: String
        var line: Int
        var column: Int?
        var message: String
    }

    static func resolve(_ path: String, in directory: URL) -> URL {
        let cleaned = path.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        let url = cleaned.hasPrefix("/") ? URL(fileURLWithPath: cleaned) : directory.appendingPathComponent(cleaned)
        return url.standardizedFileURL
    }

    // MARK: - Formats

    /// Python: the last `File "x.py", line N` frame, and the final `SomeError: message` line.
    static func pythonTraceback(_ lines: [String]) -> [Candidate] {
        let frame = /^\s*File "(.+)", line (\d+)/
        let errorLine = /^([A-Za-z_][\w.]*(Error|Exception|Interrupt|Exit|Warning)|SyntaxError|IndentationError)(:.*)?$/
        guard let messageIndex = lines.lastIndex(where: { (try? errorLine.wholeMatch(in: $0)) != nil }) else { return [] }
        let message = lines[messageIndex]
        var frames: [Candidate] = []
        for line in lines[..<messageIndex] {
            if let match = try? frame.firstMatch(in: line), let number = Int(match.output.2) {
                frames.append(Candidate(path: String(match.output.1), line: number, column: nil, message: message))
            }
        }
        // Innermost frame first: that's where it happened.
        return frames.reversed()
    }

    /// Node: `ReferenceError: x is not defined` with `at … (/path/file.js:3:5)` frames, or the `/path/file.js:3`
    /// header Node prints above a syntax error.
    static func nodeStack(_ lines: [String]) -> [Candidate] {
        let errorLine = /^(\w*Error|Error)(\s*\[\w+\])?: .*/
        guard let message = lines.first(where: { (try? errorLine.wholeMatch(in: $0)) != nil }) else { return [] }
        var result: [Candidate] = []
        let header = /^(\/[^:]+\.(?:m|c)?[jt]sx?):(\d+)$/
        for line in lines {
            if let match = try? header.wholeMatch(in: line), let number = Int(match.output.2) {
                result.append(Candidate(path: String(match.output.1), line: number, column: nil, message: message))
            }
        }
        let frame = /at (?:.*? \()?(?:file:\/\/)?(\/[^():]+):(\d+):(\d+)\)?$/
        for line in lines {
            if let match = try? frame.firstMatch(in: line), let number = Int(match.output.2) {
                result.append(Candidate(path: String(match.output.1), line: number, column: Int(match.output.3), message: message))
            }
        }
        return result
    }

    /// Java: `Exception in thread "main" java.lang.ArithmeticException: / by zero` and `at Main.main(Main.java:4)`.
    static func javaStack(_ lines: [String]) -> [Candidate] {
        guard let header = lines.firstIndex(where: { $0.hasPrefix("Exception in thread ") || $0.hasPrefix("Caused by: ") })
        else { return [] }
        let message = lines[header].replacing(#/^Exception in thread "[^"]*" /#, with: "")
        let frame = /^\s+at .+\(([^():]+\.(?:java|kt)):(\d+)\)$/
        return lines[header...].compactMap { line in
            guard let match = try? frame.wholeMatch(in: line), let number = Int(match.output.2) else { return nil }
            return Candidate(path: String(match.output.1), line: number, column: nil, message: message)
        }
    }

    /// rustc: `error[E0425]: cannot find value` then `  --> main.rs:3:5`.
    static func rustcArrow(_ lines: [String]) -> [Candidate] {
        let arrow = /^\s*--> (.+):(\d+):(\d+)$/
        var result: [Candidate] = []
        var lastError: String?
        for line in lines {
            if line.hasPrefix("error") { lastError = line }
            if let match = try? arrow.wholeMatch(in: line), let number = Int(match.output.2), let message = lastError {
                result.append(Candidate(path: String(match.output.1), line: number, column: Int(match.output.3), message: message))
                lastError = nil
            }
        }
        return result
    }

    /// One-line formats. Errors before anything else; warnings are skipped.
    static func lineFormats(_ lines: [String]) -> [Candidate] {
        var errors: [Candidate] = []
        var others: [Candidate] = []
        for line in lines {
            guard let candidate = parseLine(line) else { continue }
            let lower = candidate.message.lowercased()
            if lower.hasPrefix("warning") || lower.hasPrefix("note:") || lower.hasPrefix("note ") { continue }
            if lower.contains("error") { errors.append(candidate) } else { others.append(candidate) }
        }
        return errors + others
    }

    static func parseLine(_ line: String) -> Candidate? {
        // PHP: "PHP Parse error:  syntax error, … in /path/file.php on line 3"
        if let match = try? /^(?:PHP )?(.*(?:error|exception).*?) in (.+\.php)(?: on line |:)(\d+)$/.ignoresCase().wholeMatch(in: line),
           let number = Int(match.output.3) {
            return Candidate(path: String(match.output.2), line: number, column: nil, message: String(match.output.1))
        }
        // C#: "Program.cs(3,5): error CS0103: …"
        if let match = try? /^(.+\.cs)\((\d+),(\d+)\): (.+)$/.wholeMatch(in: line), let number = Int(match.output.2) {
            return Candidate(path: String(match.output.1), line: number, column: Int(match.output.3), message: String(match.output.4))
        }
        // Shell: "build.sh: line 2: go: command not found"
        if let match = try? /^(.+?): line (\d+): (.+)$/.wholeMatch(in: line), let number = Int(match.output.2) {
            return Candidate(path: String(match.output.1), line: number, column: nil, message: String(match.output.3))
        }
        // Ruby: "app.rb:3:in 'greet': undefined local variable … (NameError)"
        if let match = try? /^(.+\.rb):(\d+):in [^:]+: (.+)$/.wholeMatch(in: line), let number = Int(match.output.2) {
            return Candidate(path: String(match.output.1), line: number, column: nil, message: String(match.output.3))
        }
        // file:line:col: message — clang, swiftc, go, kotlinc, dart ("Error:"), zsh scripts ("f.zsh:2: …"), lua.
        if let match = try? /^(?:lua: )?([^\s:][^:]*):(\d+):(?:(\d+):)? ?(.+)$/.wholeMatch(in: line),
           let number = Int(match.output.2) {
            var message = String(match.output.4)
            for prefix in ["fatal error: ", "error: ", "Error: "] where message.hasPrefix(prefix) {
                message = "error: " + message.dropFirst(prefix.count)
            }
            return Candidate(path: String(match.output.1), line: number, column: match.output.3.flatMap { Int($0) }, message: message)
        }
        return nil
    }
}
