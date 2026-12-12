import Foundation

/// Why a file operation was refused. Messages are written for the user.
public enum FileOperationError: Error, Equatable, LocalizedError, Sendable {
    case emptyName
    case invalidName(String)
    case alreadyExists(String)
    case missing(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName: "A file or folder name must be provided."
        case .invalidName(let name): "The name “\(name)” is not valid as a file or folder name."
        case .alreadyExists(let name): "A file or folder “\(name)” already exists at this location."
        case .missing(let name): "“\(name)” no longer exists."
        case .failed(let reason): reason
        }
    }
}

/// Create, rename and trash files the way VS Code's explorer does. Never throws anything but `FileOperationError`.
public enum FileOperations {
    /// Well-known extensionless file names, so typing one in a "folder or file" field makes a file.
    public static let extensionlessFiles: Set<String> = [
        "dockerfile", "makefile", "gnumakefile", "license", "licence", "readme", "changelog", "authors", "contributing",
        "notice", "copying", "codeowners", "gemfile", "podfile", "rakefile", "procfile", "vagrantfile", "jenkinsfile",
        "brewfile", "justfile", "fastfile", "appfile", "cartfile", "berksfile", "guardfile", "capfile", "tiltfile",
        "containerfile", "pipfile", "snakefile", "caddyfile", "taskfile", "earthfile", "dangerfile", "version",
    ]

    /// Whether a name typed into a combined "new file or folder" field means a file: it has an extension, is a dotfile
    /// (`.gitignore`, `.env`), or is a well-known extensionless file (`Dockerfile`, `Makefile`, `LICENSE`).
    /// A trailing slash always means a folder.
    public static func looksLikeFile(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasSuffix("/") else { return false }
        let last = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        if last.hasPrefix(".") { return last.count > 1 && last != ".." }
        if let dot = last.lastIndex(of: "."), last.index(after: dot) < last.endIndex { return true }
        return extensionlessFiles.contains(last.lowercased())
    }

    /// Validates a name typed into the explorer. Like VS Code, `a/b/c.txt` is allowed and creates the folders between.
    /// Returns the path components on success.
    public static func validate(_ rawName: String, in directory: URL, allowNested: Bool = true) -> Result<[String], FileOperationError> {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.emptyName) }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if !allowNested, parts.count > 1 { return .failure(.invalidName(name)) }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." || part.contains(":") || part.contains("\0") {
                return .failure(.invalidName(name))
            }
            if part.utf8.count > 255 { return .failure(.invalidName(name)) }
        }
        let target = parts.reduce(directory) { $0.appendingPathComponent($1) }
        if FileManager.default.fileExists(atPath: target.path) {
            return .failure(.alreadyExists(name))
        }
        return .success(parts)
    }

    /// Creates an empty file (and any folders in its path). Returns its URL.
    public static func createFile(named name: String, in directory: URL) throws(FileOperationError) -> URL {
        let parts = try validate(name, in: directory).get()
        let target = parts.reduce(directory) { $0.appendingPathComponent($1) }
        try makeDirectory(target.deletingLastPathComponent())
        guard FileManager.default.createFile(atPath: target.path, contents: Data()) else {
            throw .failed("Couldn’t create “\(name)”. Check that you have permission to write to this folder.")
        }
        return target.standardizedFileURL
    }

    /// Creates a folder (and any folders in its path). Returns its URL.
    public static func createFolder(named name: String, in directory: URL) throws(FileOperationError) -> URL {
        let parts = try validate(name, in: directory).get()
        let target = parts.reduce(directory) { $0.appendingPathComponent($1) }
        try makeDirectory(target)
        return target.standardizedFileURL
    }

    /// Renames in place. Case-only renames (`readme.md` → `README.md`) work on case-insensitive volumes.
    public static func rename(_ url: URL, to newName: String) throws(FileOperationError) -> URL {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.fileExists(atPath: url.path) else { throw .missing(url.lastPathComponent) }
        if name == url.lastPathComponent { return url }
        let directory = url.deletingLastPathComponent()
        let target = directory.appendingPathComponent(name)
        let caseOnly = name.lowercased() == url.lastPathComponent.lowercased()
        if !caseOnly {
            _ = try validate(name, in: directory, allowNested: false).get()
        } else if case .failure(let error) = validate(name, in: directory, allowNested: false), error != .alreadyExists(name) {
            throw error
        }
        do {
            if caseOnly {
                // Two-step move so case-insensitive file systems see a real change.
                let temporary = directory.appendingPathComponent(".ulna-rename-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: url, to: temporary)
                try FileManager.default.moveItem(at: temporary, to: target)
            } else {
                try FileManager.default.moveItem(at: url, to: target)
            }
        } catch {
            throw .failed("Couldn’t rename “\(url.lastPathComponent)”: \(error.localizedDescription)")
        }
        return target.standardizedFileURL
    }

    /// Moves to the Trash (recoverable), never a permanent delete.
    /// Moves (or, with `copy`, copies) `url` into `folder`. Refuses to overwrite, and to move a folder into itself.
    /// Returns the new location, or nil when the item is already there (nothing to do).
    public static func transfer(_ url: URL, into folder: URL, copy: Bool = false) throws(FileOperationError) -> URL? {
        let source = url.standardizedFileURL
        let destinationFolder = folder.standardizedFileURL
        let name = source.lastPathComponent
        let target = destinationFolder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: source.path) else { throw .missing(name) }
        if !copy, source.deletingLastPathComponent().path == destinationFolder.path { return nil }
        if isSameOrDescendant(destinationFolder, of: source) { throw .failed("“\(name)” can’t be placed inside itself.") }
        if FileManager.default.fileExists(atPath: target.path) { throw .alreadyExists(name) }
        do {
            if copy { try FileManager.default.copyItem(at: source, to: target) } else { try FileManager.default.moveItem(at: source, to: target) }
        } catch {
            throw .failed(error.localizedDescription)
        }
        return target
    }

    public static func trash(_ url: URL) throws(FileOperationError) {
        guard FileManager.default.fileExists(atPath: url.path) else { throw .missing(url.lastPathComponent) }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            throw .failed("Couldn’t move “\(url.lastPathComponent)” to the Trash: \(error.localizedDescription)")
        }
    }

    /// Whether `url` is `ancestor` or inside it.
    public static func isSameOrDescendant(_ url: URL, of ancestor: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let base = ancestor.standardizedFileURL.path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// `url` with its `oldBase` prefix swapped for `newBase` (for renaming a folder that contains open files).
    public static func rebase(_ url: URL, from oldBase: URL, to newBase: URL) -> URL {
        let path = url.standardizedFileURL.path
        let base = oldBase.standardizedFileURL.path
        guard path.hasPrefix(base) else { return url }
        return URL(fileURLWithPath: newBase.standardizedFileURL.path + path.dropFirst(base.count)).standardizedFileURL
    }

    private static func makeDirectory(_ url: URL) throws(FileOperationError) {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw .failed("Couldn’t create folder “\(url.lastPathComponent)”: \(error.localizedDescription)")
        }
    }
}
