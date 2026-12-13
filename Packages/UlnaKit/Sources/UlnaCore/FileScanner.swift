import Foundation

/// A single directory entry.
public struct FileEntry: Hashable, Sendable, Identifiable {
    public var url: URL
    public var isDirectory: Bool
    public var id: URL { url }
    public var name: String { url.lastPathComponent }

    public init(url: URL, isDirectory: Bool) {
        self.url = url
        self.isDirectory = isDirectory
    }
}

/// Reads directories for the sidebar and the quick-open index. Never throws: unreadable entries are skipped and logged.
public enum FileScanner {
    /// Directory names that are never indexed for quick open (still visible in the tree).
    public static let indexExcludes: Set<String> = [
        ".git", "node_modules", ".build", "build", "DerivedData", ".next", "dist", ".swiftpm",
        "Pods", ".venv", "venv", "__pycache__", "target", ".gradle", ".idea", ".DS_Store",
    ]

    /// Whether a change at `path` is noise for the file watcher: it sits inside a folder that is never indexed
    /// (dependencies, build output, caches) or is a `.DS_Store`. Builds and installs write thousands of files there,
    /// and none of it can change what the editor, the file index or git status show.
    /// Only the part below `root` counts, so a project that itself lives in a folder called `build` still works.
    public static func isIgnoredForWatching(_ path: String, root: String) -> Bool {
        var relative = Substring(path)
        if path.hasPrefix(root) { relative = path.dropFirst(root.count) }
        else if !path.contains("/.git") { return false } // different spelling of the root (symlink): can't tell, so don't ignore
        for component in relative.split(separator: "/") where indexExcludes.contains(String(component)) { return true }
        return false
    }

    /// Names hidden from the sidebar entirely.
    public static let hidden: Set<String> = [".DS_Store", ".git"]

    /// Children of a directory: folders first, then files, each sorted the way Finder sorts.
    public static func children(of directory: URL) -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: keys, options: []
            )
        } catch {
            Log.files.error("Can't list \(directory.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return []
        }
        let entries = urls.compactMap { url -> FileEntry? in
            guard !hidden.contains(url.lastPathComponent) else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            return FileEntry(url: url, isDirectory: values?.isDirectory ?? false)
        }
        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// All files under `root` (relative paths), skipping excluded folders and stopping at `limit`.
    public static func allFiles(under root: URL, limit: Int = 50_000) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants],
            errorHandler: { url, error in
                Log.files.debug("Skip \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return true
            }
        ) else { return [] }
        var result: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            let isDirectory = (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory ?? false
            if isDirectory {
                if indexExcludes.contains(url.lastPathComponent) { enumerator.skipDescendants() }
                continue
            }
            if hidden.contains(url.lastPathComponent) { continue }
            result.append(url)
            if result.count >= limit { break }
        }
        return result
    }
}
