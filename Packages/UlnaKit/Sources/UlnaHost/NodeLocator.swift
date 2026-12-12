import Foundation
import UlnaCore

/// Finds the Node.js binary that runs the extension host.
public enum NodeLocator {
    public static let minimumMajorVersion = 18

    /// Order: `ULNA_NODE_PATH` (development), the copy bundled in the app, then `node` on the login-shell PATH.
    public static func locate(bundle: Bundle = .main) async -> URL? {
        let fileManager = FileManager.default
        if let override = ProcessInfo.processInfo.environment["ULNA_NODE_PATH"], fileManager.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        for name in ["node/bin/node", "node"] {
            if let url = bundle.resourceURL?.appendingPathComponent(name), fileManager.isExecutableFile(atPath: url.path),
               !isDirectory(url) { return url }
        }
        let path = await ShellEnvironment.resolve()["PATH"] ?? ShellEnvironment.augmentedPath("")
        return ShellEnvironment.which("node", path: path)
    }

    /// `node --version`, e.g. "v25.8.2" -> 25. Returns `nil` if it cannot run.
    public static func majorVersion(of node: URL) async -> Int? {
        guard let result = await ProcessRunner.run(node, arguments: ["--version"], directory: nil, environment: nil, timeout: 10),
              result.succeeded else { return nil }
        let text = result.output.trimmingCharacters(in: .whitespacesAndNewlines).drop { $0 == "v" }
        return Int(text.prefix { $0.isNumber })
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }
}
