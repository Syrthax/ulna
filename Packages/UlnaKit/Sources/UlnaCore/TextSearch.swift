import Foundation

public struct SearchOptions: Sendable, Equatable, Hashable {
    public var caseSensitive: Bool
    public var wholeWord: Bool
    public var regex: Bool

    public init(caseSensitive: Bool = false, wholeWord: Bool = false, regex: Bool = false) {
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.regex = regex
    }
}

public enum SearchError: Error, LocalizedError, Sendable, Equatable {
    case invalidPattern(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPattern(let reason): "Invalid regular expression: \(reason)"
        }
    }
}

/// Finds and replaces text for in-file find and project search. Literal queries are escaped and everything runs
/// through one `NSRegularExpression`, so case, whole-word and regex behave the same in both places.
public struct TextSearcher: Sendable {
    private let expression: NSRegularExpression
    public let options: SearchOptions

    /// Throws `SearchError.invalidPattern` for a malformed regex. An empty query is also refused (nothing to find).
    public init(query: String, options: SearchOptions) throws {
        guard !query.isEmpty else { throw SearchError.invalidPattern("empty") }
        self.options = options
        var pattern = options.regex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord {
            // Lookarounds rather than \b, so a query like `foo(` or `@name` still works as a "word".
            pattern = "(?<![\\p{L}\\p{N}_])(?:\(pattern))(?![\\p{L}\\p{N}_])"
        }
        var flags: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.caseSensitive { flags.insert(.caseInsensitive) }
        do {
            expression = try NSRegularExpression(pattern: pattern, options: flags)
        } catch {
            let text = (error as NSError).localizedDescription
            throw SearchError.invalidPattern(text.isEmpty ? "malformed pattern" : text)
        }
    }

    /// Matches in `text` (offsets are UTF-16), at most `limit`. Empty matches (such as `^`) are kept but never loop.
    public func matches(in text: NSString, limit: Int = .max, range: NSRange? = nil) -> [NSRange] {
        let search = range ?? NSRange(location: 0, length: text.length)
        var found: [NSRange] = []
        expression.enumerateMatches(in: text as String, options: [], range: search) { result, _, stop in
            guard let result else { return }
            found.append(result.range)
            if found.count >= limit { stop.pointee = true }
        }
        return found
    }

    /// The replacement for the match at `match`. For a regex query `$1` and friends expand, and `\n` / `\t` mean
    /// newline / tab.
    public func replacement(for match: NSRange, in text: NSString, template: String) -> String {
        guard options.regex else { return template }
        let string = text as String
        guard let result = expression.firstMatch(in: string, options: [.anchored], range: NSRange(
            location: match.location, length: text.length - match.location
        )), result.range == match else { return Self.expand(template) }
        return expression.replacementString(for: result, in: string, offset: 0, template: Self.expand(template))
    }

    /// Every match replaced, as `(range, replacement)` pairs in ascending order.
    public func replacements(in text: NSString, template: String, limit: Int = .max) -> [(range: NSRange, text: String)] {
        let expanded = options.regex ? Self.expand(template) : template
        var edits: [(range: NSRange, text: String)] = []
        let string = text as String
        let regex = options.regex
        expression.enumerateMatches(in: string, options: [], range: NSRange(location: 0, length: text.length)) { result, _, stop in
            guard let result else { return }
            let replacement = regex
                ? expression.replacementString(for: result, in: string, offset: 0, template: expanded)
                : template
            edits.append((result.range, replacement))
            if edits.count >= limit { stop.pointee = true }
        }
        return edits
    }

    /// `text` with all matches replaced.
    public func replacingAll(in text: String, with template: String) -> (text: String, count: Int) {
        let ns = text as NSString
        let edits = replacements(in: ns, template: template)
        guard !edits.isEmpty else { return (text, 0) }
        var result = ""
        var cursor = 0
        for edit in edits {
            result += ns.substring(with: NSRange(location: cursor, length: edit.range.location - cursor))
            result += edit.text
            cursor = edit.range.location + edit.range.length
        }
        result += ns.substring(from: cursor)
        return (result, edits.count)
    }

    /// Turns `\n`, `\t` and `\r` in a replacement template into the characters, leaving `\\` and `\$` alone.
    static func expand(_ template: String) -> String {
        var out = ""
        var iterator = template.makeIterator()
        while let character = iterator.next() {
            guard character == "\\" else { out.append(character); continue }
            guard let next = iterator.next() else { out.append("\\\\"); break }
            switch next {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "r": out.append("\r")
            default: out.append("\\"); out.append(next)
            }
        }
        return out
    }
}
