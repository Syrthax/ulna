import Foundation

/// Who last changed a line, from `git blame --porcelain`.
public struct GitBlameLine: Sendable, Equatable {
    public var commit: String
    public var author: String
    public var authorTime: Date
    public var summary: String
    /// The line hasn't been committed yet (all-zero hash).
    public var isUncommitted: Bool { commit.allSatisfy { $0 == "0" } }

    public init(commit: String, author: String, authorTime: Date, summary: String) {
        self.commit = commit
        self.author = author
        self.authorTime = authorTime
        self.summary = summary
    }

    /// `Ada Lovelace, 3 days ago • Fix the parser`.
    public func annotation(now: Date = Date()) -> String {
        if isUncommitted { return "You, uncommitted changes" }
        let age = RelativeDateTimeFormatter().localizedString(for: authorTime, relativeTo: now)
        return "\(author), \(age) • \(summary)"
    }
}

public enum GitBlameParser {
    /// The first entry of porcelain output (`-L n,n` asks for one line).
    public static func parse(_ porcelain: String) -> GitBlameLine? {
        var commit: String?
        var author = ""
        var time: TimeInterval = 0
        var summary = ""
        for line in porcelain.split(separator: "\n", omittingEmptySubsequences: false) {
            if commit == nil {
                guard let hash = line.split(separator: " ").first, hash.count >= 40,
                      hash.allSatisfy(\.isHexDigit) else { continue }
                commit = String(hash)
            } else if line.hasPrefix("\t") {
                break
            } else if line.hasPrefix("author ") {
                author = String(line.dropFirst(7))
            } else if line.hasPrefix("author-time ") {
                time = TimeInterval(line.dropFirst(12)) ?? 0
            } else if line.hasPrefix("summary ") {
                summary = String(line.dropFirst(8))
            }
        }
        guard let commit else { return nil }
        return GitBlameLine(commit: commit, author: author, authorTime: Date(timeIntervalSince1970: time), summary: summary)
    }
}
