import Foundation

/// Comma-separated globs (`*.swift, src/**, build/`) matched against paths relative to the project root.
/// A pattern without a slash matches a file or folder name anywhere (`node_modules`, `*.min.js`).
public struct GlobSet: Sendable {
    private let expressions: [NSRegularExpression]
    public var isEmpty: Bool { expressions.isEmpty }

    public init(_ patterns: String) {
        expressions = patterns.split(whereSeparator: { $0 == "," || $0 == "\n" }).compactMap { raw in
            var glob = raw.trimmingCharacters(in: .whitespaces)
            guard !glob.isEmpty else { return nil }
            // A trailing slash names a folder (`build/`), wherever it is.
            if glob.hasSuffix("/") { glob.removeLast() }
            let anchored = glob.contains("/")
            if glob.hasPrefix("./") { glob.removeFirst(2) }
            if glob.hasPrefix("/") { glob.removeFirst() }
            let body = Self.regex(for: glob)
            let pattern = anchored ? "^\(body)(/.*)?$" : "(^|.*/)\(body)(/.*)?$"
            return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
    }

    public func matches(_ relativePath: String) -> Bool {
        let range = NSRange(location: 0, length: (relativePath as NSString).length)
        return expressions.contains { $0.firstMatch(in: relativePath, options: [], range: range) != nil }
    }

    private static func regex(for glob: String) -> String {
        var out = ""
        var iterator = glob.makeIterator()
        var pending = iterator.next()
        while let character = pending {
            pending = iterator.next()
            switch character {
            case "*":
                if pending == "*" {
                    pending = iterator.next()
                    out += ".*"
                } else {
                    out += "[^/]*"
                }
            case "?": out += "[^/]"
            default: out += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        return out
    }
}

/// One hit in a file.
public struct SearchMatch: Sendable, Hashable, Identifiable {
    /// UTF-16 offset and length in the file's text.
    public let offset: Int
    public let length: Int
    /// Zero-based line, and UTF-16 column in it.
    public let line: Int
    public let column: Int
    /// The line, trimmed and capped for display, and the match's range inside it.
    public let preview: String
    public let previewRange: NSRange

    public var id: Int { offset }

    public init(offset: Int, length: Int, line: Int, column: Int, preview: String, previewRange: NSRange) {
        self.offset = offset
        self.length = length
        self.line = line
        self.column = column
        self.preview = preview
        self.previewRange = previewRange
    }
}

public struct SearchFileResult: Sendable, Hashable, Identifiable {
    public let url: URL
    public let matches: [SearchMatch]
    public var id: URL { url }

    public init(url: URL, matches: [SearchMatch]) {
        self.url = url
        self.matches = matches
    }
}

/// Searches many files at once. Pure Swift (no external tool), cancellable, and bounded: binary and huge files are
/// skipped, folders like `node_modules` are never entered, and it stops at `maxMatches`.
public enum ProjectSearch {
    public static let maxFileSize = 5 * 1024 * 1024
    public static let defaultMaxMatches = 10_000

    /// Matches in one document's text.
    public static func search(text: String, url: URL, searcher: TextSearcher, limit: Int = .max) -> SearchFileResult? {
        let ns = text as NSString
        let ranges = searcher.matches(in: ns, limit: limit)
        guard !ranges.isEmpty else { return nil }
        let index = LineIndex(ns)
        let matches: [SearchMatch] = ranges.map { range in
            let line = index.line(containing: range.location)
            let content = index.contentRange(ofLine: line)
            var preview = ns.substring(with: content)
            var lead = 0
            while lead < (preview as NSString).length, [0x20, 0x09].contains((preview as NSString).character(at: lead)) { lead += 1 }
            var matchStart = range.location - content.location - lead
            preview = (preview as NSString).substring(from: lead)
            // Long lines (minified files): show a window around the match.
            if (preview as NSString).length > 300 {
                let from = max(0, min(matchStart - 80, (preview as NSString).length - 300))
                preview = (preview as NSString).substring(with: NSRange(location: from, length: min(300, (preview as NSString).length - from)))
                matchStart -= from
            }
            let previewLength = (preview as NSString).length
            let start = min(max(matchStart, 0), previewLength)
            let length = min(range.length, previewLength - start)
            return SearchMatch(
                offset: range.location, length: range.length, line: line, column: range.location - content.location,
                preview: preview, previewRange: NSRange(location: start, length: max(length, 0))
            )
        }
        return SearchFileResult(url: url, matches: matches)
    }

    /// Streams per-file results as they complete (several files are read at once). `openText` holds unsaved buffers,
    /// which are searched instead of the files on disk.
    public static func stream(
        files: [URL], root: URL, searcher: TextSearcher, include: GlobSet, exclude: GlobSet,
        openText: [URL: String] = [:], maxMatches: Int = defaultMaxMatches
    ) -> AsyncStream<SearchFileResult> {
        AsyncStream { continuation in
            let rootPath = root.standardizedFileURL.path + "/"
            let candidates = files.filter { url in
                let path = url.standardizedFileURL.path
                let relative = path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : path
                if !include.isEmpty, !include.matches(relative) { return false }
                return exclude.isEmpty || !exclude.matches(relative)
            }
            let task = Task.detached(priority: .userInitiated) {
                var total = 0
                await withTaskGroup(of: SearchFileResult?.self) { group in
                    var iterator = candidates.makeIterator()
                    var running = 0
                    func addNext() -> Bool {
                        guard let url = iterator.next() else { return false }
                        group.addTask { Self.searchFile(url, searcher: searcher, openText: openText[url.standardizedFileURL]) }
                        running += 1
                        return true
                    }
                    while running < 6, addNext() {}
                    while let result = await group.next() {
                        running -= 1
                        if Task.isCancelled { group.cancelAll(); break }
                        if let result {
                            total += result.matches.count
                            continuation.yield(result)
                        }
                        if total >= maxMatches { group.cancelAll(); break }
                        _ = addNext()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func searchFile(_ url: URL, searcher: TextSearcher, openText: String?) -> SearchFileResult? {
        if Task.isCancelled { return nil }
        if let openText { return search(text: openText, url: url.standardizedFileURL, searcher: searcher, limit: 2_000) }
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > maxFileSize || size == 0 { return nil }
        guard let file = try? TextFile.read(url) else { return nil }
        return search(text: file.text, url: url.standardizedFileURL, searcher: searcher, limit: 2_000)
    }

    /// Replaces matches in a file on disk (one that isn't open in an editor). `offsets` limits it to specific matches
    /// (as listed in a search result); nil replaces all. Returns how many were replaced. Written atomically.
    @discardableResult
    public static func replaceOnDisk(
        _ url: URL, searcher: TextSearcher, template: String, offsets: Set<Int>? = nil
    ) throws(TextFileError) -> Int {
        let file = try TextFile.read(url)
        let ns = file.text as NSString
        var edits = searcher.replacements(in: ns, template: template)
        if let offsets { edits = edits.filter { offsets.contains($0.range.location) } }
        guard !edits.isEmpty else { return 0 }
        var result = ""
        var cursor = 0
        for edit in edits {
            result += ns.substring(with: NSRange(location: cursor, length: edit.range.location - cursor))
            result += edit.text
            cursor = edit.range.location + edit.range.length
        }
        result += ns.substring(from: cursor)
        try TextFile.write(result, to: url, encoding: file.encoding)
        return edits.count
    }
}
