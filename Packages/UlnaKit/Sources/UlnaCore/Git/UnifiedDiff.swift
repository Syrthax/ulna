import Foundation

public struct DiffLine: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable { case context, added, removed, noNewline }
    public let id: Int
    public let kind: Kind
    public let text: String
    public let oldNumber: Int?
    public let newNumber: Int?
}

public struct DiffHunk: Sendable, Hashable, Identifiable {
    public let id: Int
    public let oldStart: Int
    public let oldCount: Int
    public let newStart: Int
    public let newCount: Int
    /// The `@@ … @@ section` line.
    public let header: String
    public let lines: [DiffLine]
    /// The hunk's own text (header and body), ready to be joined to a file header and applied.
    public let raw: String

    public var addedCount: Int { lines.filter { $0.kind == .added }.count }
    public var removedCount: Int { lines.filter { $0.kind == .removed }.count }
}

/// One file's `git diff`.
public struct FileDiff: Sendable, Hashable {
    /// Everything before the first hunk (`diff --git`, `index`, `---`, `+++`), as git printed it.
    public let header: String
    public let hunks: [DiffHunk]
    public let isBinary: Bool

    public var isEmpty: Bool { hunks.isEmpty && !isBinary }

    /// A patch for `git apply` containing just `hunk`.
    public func patch(for hunk: DiffHunk) -> String {
        header + hunk.raw
    }

    /// Every line added, for a file git doesn't track yet.
    public static func allAdded(_ text: String, path: String) -> FileDiff {
        let lines = LineDiff.split(text)
        let diffLines = lines.enumerated().map {
            DiffLine(id: $0.offset, kind: .added, text: $0.element, oldNumber: nil, newNumber: $0.offset + 1)
        }
        let header = "diff --git a/\(path) b/\(path)\nnew file mode 100644\n--- /dev/null\n+++ b/\(path)\n"
        let body = lines.map { "+" + $0 }.joined(separator: "\n")
        let hunk = DiffHunk(
            id: 0, oldStart: 0, oldCount: 0, newStart: lines.isEmpty ? 0 : 1, newCount: lines.count,
            header: "@@ -0,0 +1,\(lines.count) @@", lines: diffLines, raw: "@@ -0,0 +1,\(lines.count) @@\n" + body + "\n"
        )
        return FileDiff(header: header, hunks: lines.isEmpty ? [] : [hunk], isBinary: false)
    }
}

public enum UnifiedDiffParser {
    /// Parses the output of `git diff` for a single file. Tolerates anything it doesn't recognise.
    public static func parse(_ text: String) -> FileDiff {
        let lines = text.components(separatedBy: "\n")
        var header: [String] = []
        var hunks: [DiffHunk] = []
        var isBinary = false
        var index = 0
        while index < lines.count, !lines[index].hasPrefix("@@") {
            if lines[index].hasPrefix("Binary files") || lines[index].hasPrefix("GIT binary patch") { isBinary = true }
            if !lines[index].isEmpty || !header.isEmpty { header.append(lines[index]) }
            index += 1
        }
        while index < lines.count {
            guard lines[index].hasPrefix("@@"), let range = parseRange(lines[index]) else { index += 1; continue }
            let headerLine = lines[index]
            var raw = [headerLine]
            var body: [DiffLine] = []
            var oldNumber = range.oldStart
            var newNumber = range.newStart
            index += 1
            while index < lines.count, !lines[index].hasPrefix("@@"), !lines[index].hasPrefix("diff --git") {
                let line = lines[index]
                index += 1
                guard let first = line.first else {
                    // An empty line inside a hunk is an empty context line (some tools strip the leading space).
                    if index < lines.count { raw.append(" "); body.append(context("", &oldNumber, &newNumber, body.count)) }
                    continue
                }
                raw.append(line)
                let content = String(line.dropFirst())
                switch first {
                case "+":
                    body.append(DiffLine(id: body.count, kind: .added, text: content, oldNumber: nil, newNumber: newNumber))
                    newNumber += 1
                case "-":
                    body.append(DiffLine(id: body.count, kind: .removed, text: content, oldNumber: oldNumber, newNumber: nil))
                    oldNumber += 1
                case "\\":
                    body.append(DiffLine(id: body.count, kind: .noNewline, text: content, oldNumber: nil, newNumber: nil))
                default:
                    body.append(context(content, &oldNumber, &newNumber, body.count))
                }
            }
            hunks.append(DiffHunk(
                id: hunks.count, oldStart: range.oldStart, oldCount: range.oldCount, newStart: range.newStart,
                newCount: range.newCount, header: headerLine, lines: body, raw: raw.joined(separator: "\n") + "\n"
            ))
        }
        let headerText = header.isEmpty ? "" : header.joined(separator: "\n") + "\n"
        return FileDiff(header: headerText, hunks: hunks, isBinary: isBinary)
    }

    private static func context(_ text: String, _ oldNumber: inout Int, _ newNumber: inout Int, _ id: Int) -> DiffLine {
        defer {
            oldNumber += 1
            newNumber += 1
        }
        return DiffLine(id: id, kind: .context, text: text, oldNumber: oldNumber, newNumber: newNumber)
    }

    /// `@@ -a,b +c,d @@` (counts default to 1).
    private static func parseRange(_ line: String) -> (oldStart: Int, oldCount: Int, newStart: Int, newCount: Int)? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func numbers(_ token: Substring) -> (Int, Int)? {
            let pieces = token.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let start = Int(pieces[0]) else { return nil }
            return (start, pieces.count > 1 ? Int(pieces[1]) ?? 1 : 1)
        }
        guard let old = numbers(parts[1]), let new = numbers(parts[2]) else { return nil }
        return (old.0, old.1, new.0, new.1)
    }
}
