import Foundation

/// How a stretch of the working copy differs from the committed text, for the editor gutter.
public struct LineChangeRegion: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case added, modified, deleted }
    public let kind: Kind
    /// Zero-based lines in the new text. Empty for `.deleted`, where `range.lowerBound` is the line the removed
    /// text used to sit above.
    public let lines: Range<Int>
    /// How many old lines the region replaced or removed.
    public let removedCount: Int
    /// The old text this region replaced (for reverting it).
    public let oldLines: [String]

    public init(kind: Kind, lines: Range<Int>, removedCount: Int, oldLines: [String]) {
        self.kind = kind
        self.lines = lines
        self.removedCount = removedCount
        self.oldLines = oldLines
    }
}

public enum LineDiff {
    /// Too large to diff on every keystroke.
    public static let maxLines = 30_000

    /// Regions where `new` differs from `old`, in order. Empty when equal, or when either side is too big.
    public static func regions(old: String, new: String) -> [LineChangeRegion] {
        if old == new { return [] }
        let oldLines = split(old)
        let newLines = split(new)
        guard oldLines.count <= maxLines, newLines.count <= maxLines else { return [] }
        return regions(oldLines: oldLines, newLines: newLines)
    }

    public static func regions(oldLines: [String], newLines: [String]) -> [LineChangeRegion] {
        let difference = newLines.difference(from: oldLines)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var regions: [LineChangeRegion] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < oldLines.count || newIndex < newLines.count {
            let isRemoved = oldIndex < oldLines.count && removed.contains(oldIndex)
            let isInserted = newIndex < newLines.count && inserted.contains(newIndex)
            if !isRemoved && !isInserted {
                oldIndex += 1
                newIndex += 1
                continue
            }
            let oldStart = oldIndex
            let newStart = newIndex
            while oldIndex < oldLines.count && removed.contains(oldIndex) { oldIndex += 1 }
            while newIndex < newLines.count && inserted.contains(newIndex) { newIndex += 1 }
            let removedCount = oldIndex - oldStart
            let addedCount = newIndex - newStart
            let kind: LineChangeRegion.Kind = addedCount == 0 ? .deleted : (removedCount == 0 ? .added : .modified)
            regions.append(LineChangeRegion(
                kind: kind, lines: newStart..<(newStart + addedCount), removedCount: removedCount,
                oldLines: Array(oldLines[oldStart..<oldIndex])
            ))
        }
        return regions
    }

    /// Lines without their terminators. A trailing newline doesn't produce a phantom empty line, so a file that
    /// gains a final newline reads as one added line rather than a changed last line.
    public static func split(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }
}
