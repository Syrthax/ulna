import Foundation

/// The user's login-shell environment.
///
/// Apps launched from Finder or the Dock get a minimal `PATH` (`/usr/bin:/bin:...`), so tools installed with
/// Homebrew, cargo, npm etc. would be "not found". Like VS Code, Ulna asks the login shell once at startup.
public enum ShellEnvironment {
    private static let marker = "__ULNA_ENV__"

    /// Resolves the environment, falling back to the process environment plus common tool folders.
    /// Never blocks longer than `timeout`.
    public static func resolve(timeout: TimeInterval = 4) async -> [String: String] {
        await Task.detached(priority: .userInitiated) {
            var environment = ProcessInfo.processInfo.environment
            if let fromShell = readLoginShell(timeout: timeout) {
                environment.merge(fromShell) { _, shell in shell }
            }
            environment["PATH"] = augmentedPath(environment["PATH"] ?? "")
            return environment
        }.value
    }

    /// Adds well-known tool folders if missing, so common servers are found even if the shell probe failed.
    public static func augmentedPath(_ path: String) -> String {
        var parts = path.split(separator: ":").map(String.init)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extras = [
            "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
            "\(home)/.cargo/bin", "\(home)/go/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin",
        ]
        for extra in extras where !parts.contains(extra) { parts.append(extra) }
        return parts.joined(separator: ":")
    }

    private static func readLoginShell(timeout: TimeInterval) -> [String: String]? {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: shell)
        // Login but non-interactive: avoids prompts and banners from interactive rc files.
        process.arguments = ["-l", "-c", "printf '\(marker)'; /usr/bin/env -0; printf '\(marker)'"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // Read concurrently: a large environment would otherwise fill the pipe and block the shell forever.
        let collected = LockedData()
        let finished = DispatchSemaphore(value: 0)
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                finished.signal()
            } else {
                collected.append(chunk)
            }
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            Log.app.error("Shell env probe failed to launch: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            output.fileHandleForReading.readabilityHandler = nil
            process.terminate()
            Log.app.error("Shell env probe timed out")
            return nil
        }
        return parse(collected.value)
    }

    static func parse(_ data: Data) -> [String: String]? {
        let text = String(decoding: data, as: UTF8.self)
        let pieces = text.components(separatedBy: marker)
        guard pieces.count >= 3 else { return nil }
        var result: [String: String] = [:]
        for entry in pieces[1].split(separator: "\0") {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<equals])
            let value = String(entry[entry.index(after: equals)...])
            if !key.isEmpty { result[key] = value }
        }
        return result.isEmpty ? nil : result
    }

    /// Finds an executable on a `PATH` string.
    public static func which(_ name: String, path: String) -> URL? {
        for directory in path.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}

/// Thread-safe byte accumulator.
final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
    var value: Data { lock.withLock { data } }
}
