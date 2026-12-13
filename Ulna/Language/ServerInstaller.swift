import CryptoKit
import Foundation
import Observation
import UlnaCore
import UlnaHost
import UlnaLSP

/// Installs language servers on first use, into Ulna's own folder (nothing global is touched). The toolbar bell
/// announces each install, since it downloads from npm and uses some CPU for a minute.
@MainActor
@Observable
final class ServerInstaller {
    static let shared = ServerInstaller()

    enum Activity: Equatable {
        case installing(name: String, megabytes: Int)
        case installed(name: String)
        case failed(name: String, reason: String)
    }

    private(set) var activity: Activity?

    @ObservationIgnored private var inFlight: [String: Task<Bool, Never>] = [:]
    @ObservationIgnored private var failedThisSession: Set<String> = []
    @ObservationIgnored private var prepared = false

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ulna/Servers", isDirectory: true)
    }

    func dismiss() {
        if case .installing = activity { return }
        activity = nil
    }

    /// Tells the registry where installed servers live. Cheap after the first call.
    func prepare() async {
        guard !prepared else { return }
        guard let node = await NodeLocator.locate() else { return }
        prepared = true
        ServerRegistry.managed = ManagedServers(root: Self.root, node: node)
    }

    /// Installs the recipe's packages (once per session, shared by every file waiting for it). True on success.
    func ensure(_ recipe: InstallRecipe) async -> Bool {
        if let running = inFlight[recipe.id] { return await running.value }
        guard !failedThisSession.contains(recipe.id) else { return false }
        let task = Task { await install(recipe) }
        inFlight[recipe.id] = task
        let ok = await task.value
        inFlight[recipe.id] = nil
        if !ok { failedThisSession.insert(recipe.id) }
        return ok
    }

    private func install(_ recipe: InstallRecipe) async -> Bool {
        await prepare()
        guard let node = ServerRegistry.managed?.node else {
            activity = .failed(name: recipe.name, reason: "Node.js isn't available")
            return false
        }
        activity = .installing(name: recipe.name, megabytes: recipe.approxMegabytes)
        do {
            let npm = try await Self.ensureNPM(node: node)
            let folder = Self.root.appendingPathComponent(recipe.id, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Servers start with `#!/usr/bin/env node`; give npm scripts the bundled Node on PATH too.
            let binFolder = Self.root.appendingPathComponent("bin", isDirectory: true)
            try FileManager.default.createDirectory(at: binFolder, withIntermediateDirectories: true)
            let link = binFolder.appendingPathComponent("node")
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: node)
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = binFolder.path + ":" + ShellEnvironment.augmentedPath(environment["PATH"] ?? "")
            environment["npm_config_cache"] = Self.root.appendingPathComponent("npm-cache").path
            environment["npm_config_update_notifier"] = "false"
            let arguments = [npm.path, "install", "--prefix", folder.path, "--no-audit", "--no-fund", "--loglevel=error"]
                + recipe.packages
            guard let result = await ProcessRunner.run(node, arguments: arguments, directory: folder,
                                                       environment: environment, timeout: 600) else {
                throw InstallError("couldn't start npm")
            }
            guard result.succeeded else {
                let tail = result.output.split(separator: "\n").suffix(2).joined(separator: " ")
                throw InstallError(tail.isEmpty ? "npm failed" : String(tail.prefix(160)))
            }
            activity = .installed(name: recipe.name)
            return true
        } catch {
            activity = .failed(name: recipe.name, reason: error.localizedDescription)
            return false
        }
    }

    private struct InstallError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    /// npm itself, fetched from the registry and checked against the registry's SHA-512 (the app bundles Node, not npm).
    private static func ensureNPM(node: URL) async throws -> URL {
        let folder = root.appendingPathComponent("npm-cli", isDirectory: true)
        let cli = folder.appendingPathComponent("package/bin/npm-cli.js")
        if FileManager.default.fileExists(atPath: cli.path) { return cli }

        let metaURL = URL(string: "https://registry.npmjs.org/npm/latest")!
        let (meta, _) = try await URLSession.shared.data(from: metaURL)
        guard let json = try JSONSerialization.jsonObject(with: meta) as? [String: Any],
              let dist = json["dist"] as? [String: Any],
              let tarball = (dist["tarball"] as? String).flatMap(URL.init(string:)),
              tarball.host == "registry.npmjs.org",
              let integrity = dist["integrity"] as? String, integrity.hasPrefix("sha512-"),
              let expected = Data(base64Encoded: String(integrity.dropFirst(7)))
        else { throw InstallError("unexpected reply from the npm registry") }

        let (data, _) = try await URLSession.shared.data(from: tarball)
        guard Data(SHA512.hash(data: data)) == expected else { throw InstallError("npm download failed its checksum") }

        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = folder.appendingPathComponent("npm.tgz")
        try data.write(to: archive)
        let untar = await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xzf", archive.path, "-C", folder.path],
                                            directory: nil, environment: nil, timeout: 120)
        try? FileManager.default.removeItem(at: archive)
        guard untar?.succeeded == true, FileManager.default.fileExists(atPath: cli.path) else {
            throw InstallError("couldn't unpack npm")
        }
        return cli
    }
}
