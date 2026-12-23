import Foundation

public struct ExtensionFailure: Error, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
}

/// An extension listed on Open VSX.
public struct MarketplaceExtension: Identifiable, Hashable, Sendable, Decodable {
    public let namespace: String
    public let name: String
    public let version: String
    public let displayName: String?
    public let description: String?
    public let downloadCount: Int?
    public let averageRating: Double?
    public let files: Files
    /// Per-platform builds (`darwin-arm64`, `linux-x64`, `universal`, ...), when the extension ships any.
    public let downloads: [String: String]?

    public struct Files: Hashable, Sendable, Decodable {
        public let download: String?
        public let icon: String?
        public let readme: String?
    }

    /// The platform this Mac runs, in Open VSX's naming.
    public static var currentPlatform: String {
        #if arch(arm64)
        "darwin-arm64"
        #else
        "darwin-x64"
        #endif
    }

    /// The build to download: ours if the extension ships per-platform builds (some bundle native binaries and
    /// the default file can be the Linux one), else the universal or default package.
    public var downloadURL: String? {
        if let downloads {
            if let mine = downloads[Self.currentPlatform] { return mine }
            if let universal = downloads["universal"] { return universal }
        }
        return files.download
    }

    public var id: String { "\(namespace).\(name)".lowercased() }
    public var title: String {
        if let displayName, !displayName.isEmpty { return displayName }
        return name
    }
}

struct MarketplaceSearchResponse: Decodable {
    let totalSize: Int
    let extensions: [MarketplaceExtension]
}

/// Client for the Open VSX registry (https://open-vsx.org), the marketplace Ulna uses.
public enum OpenVSXClient {
    public static let baseURL = URL(string: "https://open-vsx.org")!

    public static func searchURL(query: String, offset: Int, size: Int) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/-/search"), resolvingAgainstBaseURL: false)
        var items = [URLQueryItem(name: "size", value: String(size)), URLQueryItem(name: "offset", value: String(offset))]
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            items += [URLQueryItem(name: "sortBy", value: "downloadCount"), URLQueryItem(name: "sortOrder", value: "desc")]
        } else {
            items.append(URLQueryItem(name: "query", value: trimmed))
        }
        components?.queryItems = items
        return components?.url
    }

    public static func decodeSearch(_ data: Data) -> (total: Int, extensions: [MarketplaceExtension])? {
        guard let response = try? JSONDecoder().decode(MarketplaceSearchResponse.self, from: data) else { return nil }
        return (response.totalSize, response.extensions)
    }

    /// Full record of one extension (also carries the README link).
    public static func lookup(namespace: String, name: String) async -> MarketplaceExtension? {
        let url = baseURL.appendingPathComponent("api/\(namespace)/\(name)")
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(MarketplaceExtension.self, from: data)
    }

    public static func pageURL(for item: MarketplaceExtension) -> URL {
        baseURL.appendingPathComponent("extension/\(item.namespace)/\(item.name)")
    }

    /// Downloads a Markdown README (https only, size-capped).
    public static func readme(of item: MarketplaceExtension) async -> String? {
        guard let text = item.files.readme, let url = URL(string: text), url.scheme == "https",
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 3_000_000 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func search(query: String, offset: Int = 0, size: Int = 30) async -> Result<(total: Int, extensions: [MarketplaceExtension]), ExtensionFailure> {
        guard let url = searchURL(query: query, offset: offset, size: size) else { return .failure(ExtensionFailure("Bad search.")) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, let decoded = decodeSearch(data) else {
                return .failure(ExtensionFailure("The marketplace returned an unexpected answer."))
            }
            return .success(decoded)
        } catch {
            if (error as? URLError)?.code == .cancelled { return .failure(ExtensionFailure("")) }
            return .failure(ExtensionFailure("Could not reach the marketplace: \(error.localizedDescription)"))
        }
    }
}

public struct InstalledExtension: Identifiable, Hashable, Sendable {
    public let publisher: String
    public let name: String
    public let version: String
    public let displayName: String
    public let description: String
    public let directory: URL
    public var id: String { "\(publisher).\(name)".lowercased() }
}

/// Extensions installed under `~/Library/Application Support/Ulna/extensions`. Installing unpacks the `.vsix`
/// (a zip) the way VS Code does; activating extensions needs the extension host, which is not built yet.
public struct ExtensionStore: Sendable {
    public let root: URL

    public init(root: URL = ExtensionStore.defaultRoot) { self.root = root }

    public static var defaultRoot: URL {
        // `-UlnaExtensionsRoot <dir>`: a separate set of extensions (tests, trying extensions out safely).
        if let override = UserDefaults.standard.string(forKey: "UlnaExtensionsRoot"), !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Ulna/extensions", isDirectory: true)
    }

    public static func parseManifest(_ data: Data, directory: URL) -> InstalledExtension? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = json["name"] as? String, let publisher = json["publisher"] as? String,
              let version = json["version"] as? String else { return nil }
        func plain(_ key: String) -> String? {
            guard let text = json[key] as? String, !text.hasPrefix("%") else { return nil }   // "%key%" = unresolved l10n
            return text
        }
        return InstalledExtension(
            publisher: publisher, name: name, version: version, displayName: plain("displayName") ?? name,
            description: plain("description") ?? "", directory: directory
        )
    }

    public func installed() -> [InstalledExtension] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")) else { return nil }
            return Self.parseManifest(data, directory: folder)
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// Unpacks a `.vsix` into the store, replacing any other version of the same extension.
    public func install(vsix: URL) async -> Result<InstalledExtension, ExtensionFailure> {
        let fileManager = FileManager.default
        let scratch = fileManager.temporaryDirectory.appendingPathComponent("ulna-vsix-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: scratch) }
        do { try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true) } catch {
            return .failure(ExtensionFailure("Could not create a temporary folder."))
        }
        let unzip = await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/unzip"), arguments: ["-q", "-o", vsix.path, "-d", scratch.path],
            directory: nil, environment: nil, timeout: 120
        )
        guard unzip?.succeeded == true else { return .failure(ExtensionFailure("The extension package could not be unpacked.")) }
        let unpacked = scratch.appendingPathComponent("extension", isDirectory: true)
        guard let data = try? Data(contentsOf: unpacked.appendingPathComponent("package.json")),
              let manifest = Self.parseManifest(data, directory: unpacked) else {
            return .failure(ExtensionFailure("The package has no valid manifest."))
        }
        let folderName = "\(manifest.publisher).\(manifest.name)-\(manifest.version)"
        guard folderName.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            return .failure(ExtensionFailure("The extension has an invalid name."))
        }
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            for old in installed() where old.id == manifest.id { try? fileManager.removeItem(at: old.directory) }
            let destination = root.appendingPathComponent(folderName, isDirectory: true)
            try fileManager.moveItem(at: unpacked, to: destination)
            return .success(InstalledExtension(
                publisher: manifest.publisher, name: manifest.name, version: manifest.version,
                displayName: manifest.displayName, description: manifest.description, directory: destination
            ))
        } catch {
            return .failure(ExtensionFailure("Could not install: \(error.localizedDescription)"))
        }
    }

    public func uninstall(_ item: InstalledExtension) -> Result<Void, ExtensionFailure> {
        guard item.directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else {
            return .failure(ExtensionFailure("Refusing to remove a folder outside the extensions directory."))
        }
        do { try FileManager.default.removeItem(at: item.directory); return .success(()) } catch {
            return .failure(ExtensionFailure("Could not remove: \(error.localizedDescription)"))
        }
    }
}
