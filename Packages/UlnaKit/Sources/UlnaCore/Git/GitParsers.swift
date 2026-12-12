import Foundation

/// Parsers for git's machine-readable output. Pure functions so they can be tested without a repository.
public enum GitParsers {
    /// `git status --porcelain=v2 --branch -z`.
    public static func parseStatus(_ output: String) -> GitStatus {
        var status = GitStatus()
        let records = output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
        var index = 0
        while index < records.count {
            let record = records[index]
            index += 1
            if record.hasPrefix("# ") {
                parseHeader(record, into: &status)
            } else if record.hasPrefix("1 ") {
                // 1 XY sub mH mI mW hH hI path
                let fields = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard fields.count == 9 else { continue }
                status.changes.append(change(xy: String(fields[1]), path: String(fields[8]), original: nil))
            } else if record.hasPrefix("2 ") {
                // 2 XY sub mH mI mW hH hI Xscore path NUL origPath
                let fields = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                guard fields.count == 10 else { continue }
                let original = index < records.count ? records[index] : nil
                index += 1
                status.changes.append(change(xy: String(fields[1]), path: String(fields[9]), original: original))
            } else if record.hasPrefix("u ") {
                // u XY sub m1 m2 m3 mW h1 h2 h3 path
                let fields = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard fields.count == 11 else { continue }
                status.changes.append(GitChange(path: String(fields[10]), index: .conflicted, worktree: .conflicted))
            } else if record.hasPrefix("? ") {
                status.changes.append(GitChange(path: String(record.dropFirst(2)), index: nil, worktree: .untracked))
            }
        }
        return status
    }

    private static func parseHeader(_ record: String, into status: inout GitStatus) {
        let parts = record.dropFirst(2).split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        switch parts[0] {
        case "branch.oid": status.commit = parts[1] == "(initial)" ? nil : parts[1]
        case "branch.head": status.branch = parts[1] == "(detached)" ? nil : parts[1]
        case "branch.upstream": status.upstream = parts[1]
        case "branch.ab":
            for token in parts[1].split(separator: " ") {
                if token.hasPrefix("+") { status.ahead = Int(token.dropFirst()) ?? 0 }
                if token.hasPrefix("-") { status.behind = Int(token.dropFirst()) ?? 0 }
            }
        default: break
        }
    }

    private static func change(xy: String, path: String, original: String?) -> GitChange {
        let chars = Array(xy)
        let indexKind = chars.count == 2 ? GitChangeKind(code: chars[0]) : nil
        let worktreeKind = chars.count == 2 ? GitChangeKind(code: chars[1]) : nil
        return GitChange(path: path, originalPath: original, index: indexKind, worktree: worktreeKind)
    }

    /// Format used by `GitClient.log`: fields split by US (0x1f), records by RS (0x1e).
    public static let logFormat = "%H%x1f%h%x1f%an%x1f%at%x1f%D%x1f%s%x1e"

    public static func parseLog(_ output: String) -> [GitCommit] {
        output.split(separator: "\u{1e}").compactMap { record in
            let fields = record.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6 else { return nil }
            let hash = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hash.isEmpty else { return nil }
            let refs = fields[4].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return GitCommit(
                hash: hash, shortHash: fields[1], author: fields[2],
                date: Date(timeIntervalSince1970: TimeInterval(fields[3]) ?? 0), refs: refs, subject: fields[5]
            )
        }
    }

    /// `git for-each-ref --format=%(HEAD)%1f%(refname:short)%1f%(upstream:short)`.
    public static let branchFormat = "%(HEAD)%1f%(refname:short)%1f%(upstream:short)"

    public static func parseBranches(_ output: String) -> [GitBranch] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, !fields[1].isEmpty else { return nil }
            return GitBranch(name: fields[1], isCurrent: fields[0] == "*", upstream: fields[2].isEmpty ? nil : fields[2])
        }
    }

    /// `git stash list` lines: `stash@{0}: On main: message`.
    public static func parseStashes(_ output: String) -> [GitStash] {
        output.split(separator: "\n").compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let ref = String(line[..<colon])
            let message = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            return GitStash(ref: ref, message: message)
        }
    }
}
