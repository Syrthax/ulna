import Foundation

/// A language toolchain: the programs a run needs, and how to install or update them on macOS.
public struct Toolchain: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case commandLineTools, java, python, node, golang, rust, ruby, php, lua, kotlin, dart, dotnet, shell
    }

    public var kind: Kind
    /// Human name: "Java (JDK)", "Go"…
    public var name: String
    /// Executables that must be on `PATH`.
    public var tools: [String]
    public var installCommand: String?
    public var updateCommand: String?

    /// Whether the commands need Homebrew.
    public var usesHomebrew: Bool {
        [installCommand, updateCommand].contains { $0?.hasPrefix("brew ") == true }
    }

    public static let homebrewInstall =
        #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#

    static func brew(_ kind: Kind, _ name: String, tools: [String], formula: String, cask: Bool = false) -> Toolchain {
        let flag = cask ? " --cask" : ""
        return Toolchain(
            kind: kind, name: name, tools: tools,
            installCommand: "brew install\(flag) \(formula)", updateCommand: "brew upgrade\(flag) \(formula)"
        )
    }

    public static let commandLineTools = Toolchain(
        kind: .commandLineTools, name: "Xcode Command Line Tools", tools: [],
        installCommand: "xcode-select --install",
        updateCommand: "sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install"
    )
    // Temurin installs into /Library/Java, where `java_home` and /usr/bin/java find it; for an old JDK,
    // installing it adds a current one alongside (the newest wins).
    public static let java = Toolchain(
        kind: .java, name: "Java (JDK)", tools: ["java"],
        installCommand: "brew install --cask temurin", updateCommand: "brew install --cask temurin"
    )
    public static let python = brew(.python, "Python 3", tools: ["python3"], formula: "python")
    public static let node = brew(.node, "Node.js", tools: ["node"], formula: "node")
    public static let nodeWithNpx = brew(.node, "Node.js", tools: ["node", "npx"], formula: "node")
    public static let golang = brew(.golang, "Go", tools: ["go"], formula: "go")
    public static let rust = Toolchain(
        kind: .rust, name: "Rust", tools: ["rustc"],
        installCommand: "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh",
        updateCommand: "rustup update"
    )
    public static let ruby = brew(.ruby, "Ruby", tools: ["ruby"], formula: "ruby")
    public static let php = brew(.php, "PHP", tools: ["php"], formula: "php")
    public static let lua = brew(.lua, "Lua", tools: ["lua"], formula: "lua")
    public static let kotlin = brew(.kotlin, "Kotlin", tools: ["kotlinc", "java"], formula: "kotlin")
    public static let dart = Toolchain(
        kind: .dart, name: "Dart", tools: ["dart"],
        installCommand: "brew tap dart-lang/dart && brew install dart", updateCommand: "brew upgrade dart"
    )
    public static let dotnet = brew(.dotnet, ".NET SDK 10+", tools: ["dotnet"], formula: "dotnet-sdk", cask: true)
    public static let shell = Toolchain(kind: .shell, name: "Shell", tools: [], installCommand: nil, updateCommand: nil)
}

/// How to run one file: a shell command for the terminal, and the toolchain it depends on.
public struct RunPlan: Sendable, Equatable {
    public var command: String
    public var toolchain: Toolchain
    /// Tools that ship with the Command Line Tools (their /usr/bin stubs exist even when CLT is missing).
    public var needsCommandLineTools: Bool
    /// Short verb for the UI: "Compile and run", "Run".
    public var compiles: Bool
}

/// Picks the compile-or-interpret command for a file, like VS Code's Code Runner. Paths are single-quoted, so
/// spaces and symbols are safe. Commands run from the file's folder, so relative paths in programs work.
public enum RunPlanner {
    /// - Parameter buildDirectory: where compiled binaries go (kept out of the project folder).
    public static func plan(for file: URL, language: LanguageID, buildDirectory: URL) -> RunPlan? {
        let path = quote(file.path)
        let name = quote(file.lastPathComponent)
        let binary = quote(buildDirectory.appendingPathComponent(file.deletingPathExtension().lastPathComponent).path)
        let enterFolder = "cd \(quote(file.deletingLastPathComponent().path)) && "
        func plan(_ command: String, _ toolchain: Toolchain, clt: Bool = false, compiles: Bool = false) -> RunPlan {
            RunPlan(command: enterFolder + command, toolchain: toolchain, needsCommandLineTools: clt, compiles: compiles)
        }
        switch language.rawValue {
        case "c":
            return plan("clang -std=c17 -Wall -g \(name) -o \(binary) && \(binary)", .commandLineTools, clt: true, compiles: true)
        case "cpp":
            return plan("clang++ -std=c++20 -Wall -g \(name) -o \(binary) && \(binary)", .commandLineTools, clt: true, compiles: true)
        case "objective-c":
            return plan("clang -fobjc-arc -framework Foundation \(name) -o \(binary) && \(binary)", .commandLineTools,
                        clt: true, compiles: true)
        case "swift":
            return plan("swift \(name)", .commandLineTools, clt: true, compiles: true)
        case "java":
            // The source launcher (JDK 11+) compiles in memory: no .class files next to the source.
            return plan("java \(name)", .java, compiles: true)
        case "kotlin" where file.pathExtension == "kts":
            return plan("kotlinc -script \(name)", .kotlin, compiles: true)
        case "kotlin":
            let jar = quote(buildDirectory.appendingPathComponent(file.deletingPathExtension().lastPathComponent + ".jar").path)
            return plan("kotlinc \(name) -include-runtime -d \(jar) && java -jar \(jar)", .kotlin, compiles: true)
        case "go":
            return plan("go run \(name)", .golang, compiles: true)
        case "rust":
            return plan("rustc \(name) -o \(binary) && \(binary)", .rust, compiles: true)
        case "csharp":
            // File-based apps need .NET 10.
            return plan("dotnet run \(name)", .dotnet, compiles: true)
        case "python":
            return plan("python3 \(name)", .python)
        case "javascript":
            return plan("node \(name)", .node)
        case "typescript":
            return plan("npx --yes tsx \(name)", .nodeWithNpx)
        case "ruby":
            return plan("ruby \(name)", .ruby)
        case "php":
            return plan("php \(name)", .php)
        case "lua":
            return plan("lua \(name)", .lua)
        case "dart":
            return plan("dart run \(name)", .dart)
        case "shellscript":
            let shell = ["zsh", "sh"].contains(file.pathExtension) ? file.pathExtension : "bash"
            return plan("\(shell) \(name)", .shell)
        case "html":
            return RunPlan(command: "open \(path)", toolchain: .shell, needsCommandLineTools: false, compiles: false)
        default:
            return nil
        }
    }

    public static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
