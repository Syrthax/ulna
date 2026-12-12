import Foundation

/// Tab-stop navigation after a snippet is inserted: ⇥ jumps to the next placeholder, ⇧⇥ back, and the stops
/// follow the user's edits. Pure value logic; the editor feeds it every text change and applies the ranges.
public struct SnippetSession: Equatable, Sendable {
    public private(set) var stops: [NSRange]
    public private(set) var current = 0
    /// True once the final stop (`$0`, or the end of the snippet) has been reached.
    public private(set) var isFinished = false

    /// `origin` is where the snippet text was inserted. Nil when there is nothing to navigate.
    public init?(snippet: Snippet, origin: Int) {
        var ranges = snippet.tabStops.map { NSRange(location: origin + $0.range.location, length: $0.range.length) }
        guard !ranges.isEmpty else { return nil }
        // Like VS Code, the caret ends up after the snippet when it has no explicit `$0`.
        if !snippet.tabStops.contains(where: { $0.index == 0 }) {
            ranges.append(NSRange(location: origin + (snippet.text as NSString).length, length: 0))
        }
        guard ranges.count > 1 else { return nil }
        stops = ranges
    }

    public var currentRange: NSRange { stops[current] }

    /// The span covering all stops; a caret outside it means the user has moved on.
    public var bounds: NSRange {
        let start = stops.map(\.location).min() ?? 0
        let end = stops.map { NSMaxRange($0) }.max() ?? 0
        return NSRange(location: start, length: end - start)
    }

    /// Moves to the next (or previous) stop. Nil when already at the first stop going back.
    public mutating func advance(forward: Bool) -> NSRange? {
        guard !isFinished else { return nil }
        let target = current + (forward ? 1 : -1)
        guard stops.indices.contains(target) else { return nil }
        current = target
        if current == stops.count - 1 { isFinished = true }
        return stops[current]
    }

    /// Call for every edit before it is applied: `range` is replaced by `newLength` UTF-16 units.
    /// A stop only partly covered by the edit is dropped from the session; when the current one is lost, it ends.
    public mutating func willReplace(_ range: NSRange, newLength: Int) {
        let delta = newLength - range.length
        var lost: Set<Int> = []
        for index in stops.indices {
            let stop = stops[index]
            let inside = range.location >= stop.location && NSMaxRange(range) <= NSMaxRange(stop)
            if index == current && inside {
                stops[index].length += delta
            } else if NSMaxRange(range) <= stop.location {
                stops[index].location += delta
            } else if range.location >= NSMaxRange(stop) {
                continue
            } else if inside {
                stops[index].length += delta
            } else {
                lost.insert(index)
            }
        }
        if lost.contains(current) { isFinished = true }
    }

    /// Whether a selection still belongs to this session.
    public func contains(_ selection: NSRange) -> Bool {
        let span = bounds
        return selection.location >= span.location && NSMaxRange(selection) <= NSMaxRange(span)
    }
}
