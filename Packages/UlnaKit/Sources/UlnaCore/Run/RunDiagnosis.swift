import Foundation

/// Why a run couldn't work because of the toolchain (as opposed to a bug in the user's program).
public struct ToolchainProblem: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// Not installed (or not on PATH). `tool` is the missing executable.
        case missing(tool: String)
        /// Installed, but too old for this file or this way of running it.
        case outdated
    }

    public var reason: Reason
    public var toolchain: Toolchain
    /// The line of output that gave it away, shown to the user.
    public var evidence: String?

    public init(reason: Reason, toolchain: Toolchain, evidence: String? = nil) {
        self.reason = reason
        self.toolchain = toolchain
        self.evidence = evidence
    }

    /// The command that fixes it, if one is known.
    public var fixCommand: String? {
        switch reason {
        case .missing: toolchain.installCommand
        case .outdated: toolchain.updateCommand ?? toolchain.installCommand
        }
    }
}

/// Reads a failed run's output for the signatures of a missing or outdated compiler/interpreter.
/// Ordinary compile errors and crashes in the user's program are deliberately *not* matched.
public enum RunDiagnoser {
    public static func diagnose(output: String, plan: RunPlan) -> ToolchainProblem? {
        let text = stripANSI(output)
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        func line(containing needle: String) -> String? {
            lines.first { $0.localizedCaseInsensitiveContains(needle) }?.trimmingCharacters(in: .whitespaces)
        }

        // The Command Line Tools stubs in /usr/bin (clang, swift, python3, git…).
        for needle in ["xcrun: error: invalid active developer path", "No developer tools were found",
                       "requires the command line developer tools"] {
            if let evidence = line(containing: needle) {
                return ToolchainProblem(reason: .missing(tool: "xcode-select"), toolchain: .commandLineTools, evidence: evidence)
            }
        }
        if let evidence = line(containing: "Unable to locate a Java Runtime") {
            let toolchain = plan.toolchain.kind == .kotlin ? Toolchain.java : plan.toolchain
            return ToolchainProblem(reason: .missing(tool: "java"), toolchain: toolchain, evidence: evidence)
        }
        if let (tool, evidence) = commandNotFound(in: lines) {
            return ToolchainProblem(reason: .missing(tool: tool), toolchain: toolchain(for: tool, plan: plan), evidence: evidence)
        }
        for needle in outdatedSignatures[plan.toolchain.kind, default: []] + genericOutdated {
            if let evidence = line(containing: needle) {
                return ToolchainProblem(reason: .outdated, toolchain: plan.toolchain, evidence: evidence)
            }
        }
        return nil
    }

    /// zsh: "zsh: command not found: go"; bash/sh: "bash: go: command not found".
    static func commandNotFound(in lines: [String]) -> (String, String)? {
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let range = trimmed.range(of: "command not found: ") {
                let tool = trimmed[range.upperBound...].split(separator: " ").first.map(String.init) ?? ""
                if !tool.isEmpty { return (tool, trimmed) }
            }
            if trimmed.hasSuffix(": command not found") {
                let parts = trimmed.dropLast(": command not found".count).split(separator: ":")
                if let tool = parts.last?.trimmingCharacters(in: .whitespaces), !tool.isEmpty { return (tool, trimmed) }
            }
        }
        return nil
    }

    /// The toolchain that provides `tool`; the plan's own when unknown.
    static func toolchain(for tool: String, plan: RunPlan) -> Toolchain {
        if plan.toolchain.tools.contains(tool) { return plan.toolchain }
        switch tool {
        case "clang", "clang++", "swift", "swiftc", "make", "git": return .commandLineTools
        case "java", "javac": return .java
        case "node", "npx", "npm": return .node
        case "python3", "python", "pip3": return .python
        case "go": return .golang
        case "rustc", "cargo", "rustup": return .rust
        case "ruby": return .ruby
        case "php": return .php
        case "lua": return .lua
        case "kotlinc": return .kotlin
        case "dart": return .dart
        case "dotnet": return .dotnet
        default: return plan.toolchain
        }
    }

    /// Messages that mean "your compiler/runtime is too old", per toolchain.
    static let outdatedSignatures: [Toolchain.Kind: [String]] = [
        .java: [
            "UnsupportedClassVersionError", "has been compiled by a more recent version",
            "invalid source release", "invalid target release", "not supported in -source",
            // JDK 8 and older have no source launcher: `java Main.java` looks for a class named "Main.java".
            "Could not find or load main class", "ClassNotFoundException: ",
        ],
        .commandLineTools: [
            "invalid value 'c++20' in '-std=", "invalid value 'c17' in '-std=",
            "compiled with Swift", "cannot be imported by the Swift", "is only available in macOS",
            "unable to find utility", "SDK does not contain",
        ],
        .golang: ["requires go >=", "go.mod requires go", "go: updates to go.mod needed", "toolchain not available"],
        .rust: ["edition 2024 is unstable", "is unstable", "requires rustc", "use of unstable library feature"],
        .node: [
            "requires Node", "Unsupported engine", "ERR_UNKNOWN_FILE_EXTENSION", "is not a supported Node",
            "notsup", "SyntaxError: Unexpected token '?'", "SyntaxError: Unexpected token '.'",
        ],
        .python: ["requires Python", "requires a different Python", "is not supported on this Python"],
        .dotnet: ["Couldn't find a project to run", "does not support file-based", "requires .NET"],
        .kotlin: ["was compiled with an incompatible version of Kotlin", "UnsupportedClassVersionError"],
        .dart: ["requires SDK version", "language version"],
        .ruby: ["requires Ruby version", "required ruby version"],
        .php: ["requires PHP", "your PHP version"],
    ]

    static let genericOutdated = [
        "requires a newer version", "needs a newer version", "or newer is required", "or later is required",
        "or higher is required", "version is too old", "is too old",
    ]

    /// Removes terminal escape sequences (colours, OSC titles) so plain text matching works.
    public static func stripANSI(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var scalars = text.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            guard scalar == "\u{1B}" else {
                if scalar != "\r" { result.append(scalar) }
                continue
            }
            guard let next = scalars.next() else { break }
            if next == "[" {
                // CSI: parameters then a final byte in @...~
                while let byte = scalars.next(), !(0x40...0x7E).contains(byte.value) {}
            } else if next == "]" {
                // OSC: until BEL or ESC \
                while let byte = scalars.next() {
                    if byte == "\u{07}" { break }
                    if byte == "\u{1B}" { _ = scalars.next(); break }
                }
            }
        }
        return String(result)
    }
}
