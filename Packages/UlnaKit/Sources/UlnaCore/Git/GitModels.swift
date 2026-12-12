import Foundation

public enum GitChangeKind: Sendable, Hashable {
    case modified, added, deleted, renamed, copied, typeChanged, untracked, conflicted

    /// The one-letter badge shown next to a file (VS Code style).
    public var letter: String {
        switch self {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        case .untracked: "U"
        case .conflicted: "!"
        }
    }

    init?(code: Character) {
        switch code {
        case "M": self = .modified
        case "A": self = .added
        case "D": self = .deleted
        case "R": self = .renamed
        case "C": self = .copied
        case "T": self = .typeChanged
        default: return nil
        }
    }
}

/// One path in `git status`. A path can be both staged and modified again in the work tree.
public struct GitChange: Identifiable, Hashable, Sendable {
    /// Relative to the repository root.
    public let path: String
    public let originalPath: String?
    public let index: GitChangeKind?
    public let worktree: GitChangeKind?
    public var id: String { path }
    public var isConflicted: Bool { index == .conflicted }
    public var isUntracked: Bool { worktree == .untracked }

    public init(path: String, originalPath: String? = nil, index: GitChangeKind?, worktree: GitChangeKind?) {
        self.path = path
        self.originalPath = originalPath
        self.index = index
        self.worktree = worktree
    }
}

public struct GitStatus: Sendable, Equatable {
    /// `nil` when HEAD is detached.
    public var branch: String?
    public var commit: String?
    public var upstream: String?
    public var ahead = 0
    public var behind = 0
    public var changes: [GitChange] = []

    public init() {}

    public var isDetached: Bool { branch == nil }
    public var conflicts: [GitChange] { changes.filter(\.isConflicted) }
    public var staged: [GitChange] { changes.filter { !$0.isConflicted && $0.index != nil } }
    /// Work-tree changes, untracked files included.
    public var unstaged: [GitChange] { changes.filter { !$0.isConflicted && $0.worktree != nil } }
}

public struct GitCommit: Identifiable, Hashable, Sendable {
    public let hash: String
    public let shortHash: String
    public let author: String
    public let date: Date
    public let refs: [String]
    public let subject: String
    public var id: String { hash }
}

public struct GitBranch: Identifiable, Hashable, Sendable {
    public let name: String
    public let isCurrent: Bool
    public let upstream: String?
    public var id: String { name }
}

public struct GitStash: Identifiable, Hashable, Sendable {
    public let ref: String
    public let message: String
    public var id: String { ref }
}

// MARK: - GitHub

public struct GitHubRepo: Hashable, Sendable {
    public let owner: String
    public let name: String
    public var webURL: URL? { URL(string: "https://github.com/\(owner)/\(name)") }
    public var fullName: String { "\(owner)/\(name)" }

    /// Understands `https://github.com/o/r(.git)`, `git@github.com:o/r.git` and `ssh://git@github.com/o/r.git`.
    public static func parse(remoteURL: String) -> GitHubRepo? {
        var text = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let path: Substring
        if let range = text.range(of: "github.com:"), !text.contains("://") {
            path = text[range.upperBound...]
        } else if let range = text.range(of: "github.com/") {
            path = text[range.upperBound...]
        } else {
            return nil
        }
        text = String(path)
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/").map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return GitHubRepo(owner: parts[0], name: parts[1])
    }
}

public struct GitHubPullRequest: Identifiable, Hashable, Sendable, Decodable {
    public let number: Int
    public let title: String
    public let url: String
    public let isDraft: Bool
    public let headRefName: String
    public let author: Author?
    public var id: Int { number }

    public struct Author: Hashable, Sendable, Decodable { public let login: String }
}

public struct GitHubIssue: Identifiable, Hashable, Sendable, Decodable {
    public let number: Int
    public let title: String
    public let url: String
    public var id: Int { number }
}
