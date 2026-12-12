import Foundation

/// Finds clones of GitHub repositories already on this Mac by reading each folder's `.git/config` (no processes spawned).
public enum LocalRepositories {
    /// Where people usually keep code, relative to the home folder.
    public static let commonRoots = ["projects", "ICode", "Developer", "Code", "code", "dev", "src", "repos", "GitHub", "Github", "Sites", "Documents/GitHub", "Documents/Projects", "Desktop"]

    /// `owner/name` (lowercased) -> folder, for every repository found under `roots` (two levels deep) and in `known` folders.
    public static func index(roots: [URL], known: [URL]) -> [String: URL] {
        var found: [String: URL] = [:]
        func consider(_ folder: URL) {
            guard let name = originRepository(of: folder)?.fullName.lowercased(), found[name] == nil else { return }
            found[name] = folder
        }
        for folder in known { consider(folder) }
        let fm = FileManager.default
        for root in roots {
            guard let level1 = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for first in level1 where isDirectory(first) {
                consider(first)
                guard let level2 = try? fm.contentsOfDirectory(at: first, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
                for second in level2 where isDirectory(second) { consider(second) }
            }
        }
        return found
    }

    /// The GitHub repository a folder's `origin` (or any) remote points at.
    public static func originRepository(of folder: URL) -> GitHubRepo? {
        let config = folder.appendingPathComponent(".git/config")
        guard let text = try? String(contentsOf: config, encoding: .utf8) else { return nil }
        return parseRemote(config: text)
    }

    static func parseRemote(config: String) -> GitHubRepo? {
        var current = ""
        var urls: [String: String] = [:]
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { current = line; continue }
            if current.hasPrefix("[remote"), line.hasPrefix("url"), let equals = line.firstIndex(of: "=") {
                urls[current] = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        let preferred = urls["[remote \"origin\"]"] ?? urls.values.sorted().first
        return preferred.flatMap { GitHubRepo.parse(remoteURL: $0) }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }
}
