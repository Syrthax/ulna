import Foundation

/// Checks, before running, that a plan's toolchain is installed. Runs a few tiny probes off the main thread.
public enum ToolchainCheck {
    /// The problem that would stop `plan` from running, or nil when everything needed is there.
    /// - Parameter path: the user's login-shell `PATH` (apps launched from Finder get a minimal one).
    public static func problem(for plan: RunPlan, path: String) async -> ToolchainProblem? {
        await Task.detached(priority: .userInitiated) { () -> ToolchainProblem? in
            for tool in plan.toolchain.tools where ShellEnvironment.which(tool, path: path) == nil {
                return ToolchainProblem(reason: .missing(tool: tool), toolchain: plan.toolchain)
            }
            // /usr/bin/clang, swift, python3 exist even without the Command Line Tools: they only offer to
            // install them. So ask xcode-select whether a developer folder is set up.
            let usesStub = plan.needsCommandLineTools
                || (plan.toolchain.tools.contains("python3")
                    && ShellEnvironment.which("python3", path: path)?.path == "/usr/bin/python3")
            if usesStub, !succeeds("/usr/bin/xcode-select", ["-p"]) {
                return ToolchainProblem(reason: .missing(tool: "xcode-select"), toolchain: .commandLineTools)
            }
            // Likewise /usr/bin/java is a stub that fails when no JDK is installed.
            let javaPath = ShellEnvironment.which("java", path: path)?.path
            if plan.toolchain.tools.contains("java"), javaPath == "/usr/bin/java",
               !succeeds("/usr/libexec/java_home", []) {
                return ToolchainProblem(reason: .missing(tool: "java"), toolchain: .java)
            }
            return nil
        }.value
    }

    /// Whether Homebrew is installed (fix commands for most toolchains use it).
    public static func hasHomebrew(path: String) -> Bool {
        ShellEnvironment.which("brew", path: path) != nil
    }

    /// Runs a probe with a 5 s limit; output is discarded.
    static func succeeds(_ executable: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return false }
        if done.wait(timeout: .now() + 5) == .timedOut {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }
}

/// The login shell's PATH, resolved once per app run.
public actor LoginPath {
    public static let shared = LoginPath()
    private var cached: Task<String, Never>?

    public func value() async -> String {
        if let cached { return await cached.value }
        let task = Task { await ShellEnvironment.resolve()["PATH"] ?? ShellEnvironment.augmentedPath("") }
        cached = task
        return await task.value
    }
}
