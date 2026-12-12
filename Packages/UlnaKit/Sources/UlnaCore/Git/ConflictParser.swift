import Foundation

/// One merge-conflict block in a file: `<<<<<<<` current `=======` incoming `>>>>>>>` (with an optional `|||||||` base).
public struct ConflictBlock: Sendable, Hashable, Identifiable {
    public enum Resolution: Sendable { case current, incoming, both, base }

    /// Zero-based line numbers of the marker lines.
    public let start: Int
    public let base: Int?
    public let separator: Int
    public let end: Int
    public let currentLabel: String
    public let incomingLabel: String
    public var id: Int { start }

    public var currentLines: Range<Int> { (start + 1)..<(base ?? separator) }
    public var incomingLines: Range<Int> { (separator + 1)..<end }
    public var baseLines: Range<Int>? { base.map { ($0 + 1)..<separator } }
    /// All lines of the block, markers included.
    public var lines: ClosedRange<Int> { start...end }

    /// The text that replaces the whole block for `resolution`.
    public func replacement(_ resolution: Resolution, in lines: [String]) -> [String] {
        func slice(_ range: Range<Int>) -> [String] { Array(lines[range.clamped(to: 0..<lines.count)]) }
        switch resolution {
        case .current: return slice(currentLines)
        case .incoming: return slice(incomingLines)
        case .both: return slice(currentLines) + slice(incomingLines)
        case .base: return baseLines.map(slice) ?? []
        }
    }
}

public enum ConflictParser {
    /// Cheap check used before parsing on every edit.
    public static func mayContainConflicts(_ text: String) -> Bool {
        text.contains("<<<<<<< ") || text.contains("<<<<<<<\n")
    }

    /// Well-formed blocks only: a stray marker (in a Markdown rule, say) without its partners is ignored.
    public static func blocks(in lines: [String]) -> [ConflictBlock] {
        var found: [ConflictBlock] = []
        var index = 0
        while index < lines.count {
            guard lines[index].hasPrefix("<<<<<<<") else { index += 1; continue }
            let start = index
            var base: Int?
            var separator: Int?
            var end: Int?
            var cursor = index + 1
            scan: while cursor < lines.count {
                let line = lines[cursor]
                if line.hasPrefix("<<<<<<<") { break scan } // a new block begins: this one is malformed
                if line.hasPrefix("|||||||"), separator == nil, base == nil { base = cursor }
                else if line == "=======" || line.hasPrefix("======= "), separator == nil { separator = cursor }
                else if line.hasPrefix(">>>>>>>"), separator != nil {
                    end = cursor
                    break scan
                }
                cursor += 1
            }
            if let separator, let end {
                found.append(ConflictBlock(
                    start: start, base: base, separator: separator, end: end,
                    currentLabel: label(lines[start], marker: "<<<<<<<"), incomingLabel: label(lines[end], marker: ">>>>>>>")
                ))
                index = end + 1
            } else {
                index = max(cursor, start + 1)
            }
        }
        return found
    }

    public static func blocks(in text: String) -> [ConflictBlock] {
        blocks(in: text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 })
    }

    private static func label(_ line: String, marker: String) -> String {
        line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
    }

    /// `text` with `block` resolved. Keeps the file's line endings.
    public static func resolve(_ block: ConflictBlock, as resolution: ConflictBlock.Resolution, in text: String) -> String {
        let ending = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard block.end < lines.count else { return text }
        let replacement = block.replacement(resolution, in: lines)
        lines.replaceSubrange(block.lines, with: replacement)
        return lines.joined(separator: ending)
    }
}
