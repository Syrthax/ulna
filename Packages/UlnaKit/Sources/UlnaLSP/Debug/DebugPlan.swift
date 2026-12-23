import Foundation
import UlnaCore

/// How to debug one file: an optional build step with debug info, the adapter to start, and its launch arguments.
public struct DebugPlan: Sendable, Equatable {
    public enum Adapter: String, Sendable, Equatable {
        /// LLDB's adapter, shipped with Xcode and the Command Line Tools (C, C++, Objective-C, Swift, Rust).
        case lldb
        /// Microsoft's Python adapter (`debugpy`), installed into Ulna's own folder on first use.
        case debugpy
    }

    public var adapter: Adapter
    /// Arguments for the build tool, run from the file's folder. nil for interpreted languages.
    public var build: [String]?
    /// The `launch` request's arguments (`program` and `cwd` always set).
    public var launch: JSONValue
    /// Short name for the UI.
    public var languageName: String

    public static func plan(for file: URL, language: LanguageID, buildDirectory: URL) -> DebugPlan? {
        let folder = file.deletingLastPathComponent().path
        let binary = buildDirectory.appendingPathComponent(file.deletingPathExtension().lastPathComponent + "-debug").path
        func native(_ build: [String], _ name: String) -> DebugPlan {
            DebugPlan(
                adapter: .lldb, build: build,
                launch: ["program": .string(binary), "cwd": .string(folder), "args": [], "stopOnEntry": false],
                languageName: name
            )
        }
        let name = file.lastPathComponent
        switch language.rawValue {
        case "c": return native(["clang", "-std=c17", "-g", "-O0", name, "-o", binary], "C")
        case "cpp": return native(["clang++", "-std=c++20", "-g", "-O0", name, "-o", binary], "C++")
        case "objective-c":
            return native(["clang", "-fobjc-arc", "-framework", "Foundation", "-g", "-O0", name, "-o", binary], "Objective-C")
        case "swift": return native(["swiftc", "-g", "-Onone", name, "-o", binary], "Swift")
        case "rust": return native(["rustc", "-g", "-C", "opt-level=0", name, "-o", binary], "Rust")
        case "python":
            return DebugPlan(
                adapter: .debugpy, build: nil,
                launch: [
                    "program": .string(file.path), "cwd": .string(folder), "console": "internalConsole",
                    "justMyCode": true, "redirectOutput": true,
                ],
                languageName: "Python"
            )
        default:
            return nil
        }
    }

    /// Languages that can be debugged, for messages.
    public static let supportedNames = "C, C++, Objective-C, Swift, Rust and Python"

    /// The path with every symlink resolved, as compilers record it in debug info (`/var` → `/private/var`).
    /// Foundation's `resolvingSymlinksInPath` deliberately keeps `/var`, so adapters would never match it.
    public static func canonicalPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// Keeps breakpoint lines on the same code while the text above them changes.
public enum BreakpointShift {
    /// - Parameters:
    ///   - line: the zero-based line where the edit starts.
    ///   - removedLines: line breaks the edit removed; `addedLines`: line breaks it inserted.
    ///   - atLineStart: the edit starts at column 0 and only inserts, so a breakpoint on that line moves down with it.
    public static func shift(_ lines: Set<Int>, editLine line: Int, removedLines: Int, addedLines: Int, atLineStart: Bool = false) -> Set<Int> {
        let delta = addedLines - removedLines
        guard delta != 0 else { return lines }
        var result = Set<Int>()
        for breakpoint in lines {
            if breakpoint < line || (breakpoint == line && !(atLineStart && removedLines == 0)) {
                result.insert(breakpoint)
            } else if breakpoint <= line + removedLines, breakpoint > line {
                // Its line was joined into the edited one.
                result.insert(line)
            } else {
                result.insert(max(line, breakpoint + delta))
            }
        }
        return result
    }
}
