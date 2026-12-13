import Foundation
import UlnaCore

/// Filters and orders completion items for a typed prefix, VS Code style:
/// fuzzy score first, then recently accepted items, then the server's `sortText`.
public enum CompletionRanking {
    public struct Ranked: Sendable, Identifiable {
        public var item: CompletionItem
        public var score: Int
        public var matches: [Int]
        public var id: Int { item.id }
    }

    public static func rank(_ items: [CompletionItem], prefix: String, memory: CompletionMemory?, limit: Int = 200) -> [Ranked] {
        var ranked: [Ranked] = []
        ranked.reserveCapacity(min(items.count, limit))
        for item in items {
            guard let score = FuzzyMatcher.score(pattern: prefix, in: item.filterText) else { continue }
            var total = score
            if item.preselect { total += 4 }
            if let boost = memory?.boost(label: item.label, prefix: prefix) { total += boost }
            ranked.append(Ranked(
                item: item, score: total, matches: FuzzyMatcher.matchedIndices(pattern: prefix, in: item.displayLabel)
            ))
        }
        // Scores within a small band count as equal, so the server's own relevance (`sortText`)
        // decides between them, as in VS Code. Exact-case prefix matches always win.
        ranked.sort { lhs, rhs in
            let leftCase = lhs.item.filterText.hasPrefix(prefix)
            let rightCase = rhs.item.filterText.hasPrefix(prefix)
            if leftCase != rightCase, !prefix.isEmpty { return leftCase }
            let leftBand = lhs.score / 6
            let rightBand = rhs.score / 6
            if leftBand != rightBand { return leftBand > rightBand }
            if lhs.item.sortText != rhs.item.sortText { return lhs.item.sortText < rhs.item.sortText }
            return lhs.item.label < rhs.item.label
        }
        return Array(ranked.prefix(limit))
    }

    /// Suggestions when no language server answers: the language's keywords plus identifier words from the
    /// document, most frequent first. `current` is the word being typed (never suggested to itself).
    public static func documentWords(
        in text: String, excluding current: String, keywords: [String] = [], snippets: [SnippetTemplate] = [],
        builtins: [String] = [], valueKeywordsOnly excluded: Set<String> = [],
        limit: Int = 5000
    ) -> [CompletionItem] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        var word = ""
        func flush() {
            if word.count >= 3, word != current, !(word.first?.isNumber ?? true) {
                if let count = counts[word] { counts[word] = count + 1 } else {
                    counts[word] = 1
                    order.append(word)
                }
            }
            word = ""
        }
        for character in text.prefix(2_000_000) {
            if character.isLetter || character.isNumber || character == "_" || character == "$" {
                word.append(character)
            } else {
                flush()
                if order.count >= limit { break }
            }
        }
        flush()

        // A snippet replaces the bare keyword of the same name (`for` expands, not just completes).
        let keywordSet = Set(keywords).union(snippets.map(\.label))
        let ranked = order.enumerated()
            .filter { !keywordSet.contains($0.element) }
            .sorted { lhs, rhs in
                let left = counts[lhs.element] ?? 0, right = counts[rhs.element] ?? 0
                return left == right ? lhs.offset < rhs.offset : left > right
            }
            .map(\.element)
        var items: [CompletionItem] = []
        for (rank, word) in ranked.enumerated() {
            let json: JSONValue = ["label": .string(word), "kind": 1, "sortText": .string("a" + String(format: "%06d", rank))]
            if let item = CompletionItem(json: json, index: items.count) { items.append(item) }
        }
        for snippet in snippets {
            let json: JSONValue = [
                "label": .string(snippet.label), "kind": 15, "detail": .string(snippet.detail),
                "insertText": .string(snippet.body), "insertTextFormat": 2, "sortText": .string("0" + snippet.label),
            ]
            if let item = CompletionItem(json: json, index: items.count) { items.append(item) }
        }
        // Built-in names (print, int…) follow the document's own words but come before plain keywords.
        let known = Set(order)
        for (position, name) in builtins.enumerated() where name != current && !known.contains(name) {
            let isType = name.first?.isUppercase == true
            let kind: JSONValue = isType ? 7 : 3
            let json: JSONValue = ["label": .string(name), "kind": kind, "sortText": .string("a9" + String(format: "%04d", position))]
            if let item = CompletionItem(json: json, index: items.count) { items.append(item) }
        }
        for keyword in keywords where keyword != current && !excluded.contains(keyword)
            && !snippets.contains(where: { $0.label == keyword }) {
            let json: JSONValue = ["label": .string(keyword), "kind": 14, "sortText": .string("b" + keyword)]
            if let item = CompletionItem(json: json, index: items.count) { items.append(item) }
        }
        return items
    }
}

/// Remembers accepted completions so they rank higher next time (in memory, per app run, bounded).
public final class CompletionMemory: @unchecked Sendable {
    private struct Entry { var count: Int; var lastUsed: Date; var prefixes: Set<String> }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let capacity: Int

    public init(capacity: Int = 1000) { self.capacity = capacity }

    public func record(label: String, prefix: String, at date: Date = Date()) {
        lock.withLock {
            var entry = entries[label] ?? Entry(count: 0, lastUsed: date, prefixes: [])
            entry.count += 1
            entry.lastUsed = date
            if !prefix.isEmpty { entry.prefixes.insert(String(prefix.prefix(8)).lowercased()) }
            entries[label] = entry
            if entries.count > capacity, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
                entries.removeValue(forKey: oldest.key)
            }
        }
    }

    /// Bonus points for an item: used with this same prefix before, used often, used recently.
    public func boost(label: String, prefix: String, now: Date = Date()) -> Int? {
        lock.withLock {
            guard let entry = entries[label] else { return nil }
            var bonus = min(entry.count, 5)
            if entry.prefixes.contains(String(prefix.prefix(8)).lowercased()) { bonus += 10 }
            if now.timeIntervalSince(entry.lastUsed) < 600 { bonus += 3 }
            return bonus
        }
    }
}
