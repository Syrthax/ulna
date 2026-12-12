import Foundation

/// A zero-based line and UTF-16 column, the coordinate system LSP and VS Code use by default.
public struct TextPosition: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public var line: Int
    public var character: Int

    public init(line: Int, character: Int) {
        self.line = line
        self.character = character
    }

    public static func < (lhs: TextPosition, rhs: TextPosition) -> Bool {
        lhs.line == rhs.line ? lhs.character < rhs.character : lhs.line < rhs.line
    }

    public var description: String { "\(line):\(character)" }
}

/// A half-open range of `TextPosition`s.
public struct TextSpan: Hashable, Sendable, Codable {
    public var start: TextPosition
    public var end: TextPosition

    public init(start: TextPosition, end: TextPosition) {
        self.start = min(start, end)
        self.end = max(start, end)
    }
}

/// The one place in Ulna that converts between UTF-16 offsets, `NSRange` and line/column positions.
///
/// Every conversion **clamps** instead of trapping: out-of-range input is pulled to the nearest valid
/// location, and a location is never left between the two halves of a surrogate pair or a `\r\n`.
/// Anything that hands a range to AppKit must pass it through here first.
public struct LineIndex: Sendable {
    /// UTF-16 offset where each line starts. Always non-empty; `lineStarts[0] == 0`.
    public private(set) var lineStarts: [Int]
    /// Total UTF-16 length of the text.
    public private(set) var length: Int
    private var units: [UInt16]

    public init(_ text: String) {
        self.init(utf16: Array(text.utf16))
    }

    public init(_ text: NSString) {
        let count = text.length
        var buffer = [UInt16](repeating: 0, count: count)
        if count > 0 {
            buffer.withUnsafeMutableBufferPointer { pointer in
                if let base = pointer.baseAddress {
                    text.getCharacters(base, range: NSRange(location: 0, length: count))
                }
            }
        }
        self.init(utf16: buffer)
    }

    init(utf16 units: [UInt16]) {
        self.units = units
        self.length = units.count
        var starts = [0]
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == 0x0D { // \r
                if index + 1 < units.count, units[index + 1] == 0x0A { index += 1 }
                starts.append(index + 1)
            } else if unit == 0x0A { // \n
                starts.append(index + 1)
            }
            index += 1
        }
        self.lineStarts = starts
    }

    public var lineCount: Int { lineStarts.count }

    // MARK: - Incremental update

    /// Applies an edit in place: rescans only the edited lines and shifts the rest, instead of re-reading the
    /// whole document. The result always equals `LineIndex(newText)` (fuzz-tested). Out-of-range input falls
    /// back to clamping, never trapping.
    public mutating func replace(_ range: NSRange, with replacement: [UInt16]) {
        let start = max(0, min(range.location, length))
        let end = max(start, min(range.location + range.length, length))
        units.replaceSubrange(start..<end, with: replacement)
        let delta = replacement.count - (end - start)
        length = units.count

        // From the start of the line before the edit (a `\r` there may pair with an inserted `\n`)...
        let editLine = lineIndexAtOrBefore(start)
        let begin = lineStarts[max(0, editLine - 1)]
        // ...to just past the first line break after the inserted text.
        var scanEnd = start + replacement.count
        while scanEnd < units.count, units[scanEnd] != 0x0A, units[scanEnd] != 0x0D { scanEnd += 1 }
        if scanEnd < units.count {
            scanEnd += units[scanEnd] == 0x0D && scanEnd + 1 < units.count && units[scanEnd + 1] == 0x0A ? 2 : 1
        }
        var fresh: [Int] = []
        var index = begin
        while index < scanEnd {
            let unit = units[index]
            if unit == 0x0D {
                if index + 1 < units.count, units[index + 1] == 0x0A { index += 1 }
                fresh.append(index + 1)
            } else if unit == 0x0A {
                fresh.append(index + 1)
            }
            index += 1
        }
        // Old starts in (begin, scanEnd - delta] are replaced by `fresh`; later ones shift by delta.
        let oldEnd = scanEnd - delta
        let lower = firstIndex(greaterThan: begin)
        let upper = firstIndex(greaterThan: oldEnd)
        var tail = Array(lineStarts[upper...])
        for position in tail.indices { tail[position] += delta }
        lineStarts.replaceSubrange(lower..., with: fresh + tail)
    }

    /// Index of the last line start ≤ offset.
    private func lineIndexAtOrBefore(_ offset: Int) -> Int {
        max(0, firstIndex(greaterThan: offset) - 1)
    }

    /// First index in `lineStarts` whose value is > `value` (binary search).
    private func firstIndex(greaterThan value: Int) -> Int {
        var low = 0
        var high = lineStarts.count
        while low < high {
            let mid = (low + high) / 2
            if lineStarts[mid] > value { high = mid } else { low = mid + 1 }
        }
        return low
    }

    // MARK: - Offsets

    /// Clamps an offset into `0...length` and off any surrogate-pair or CRLF midpoint.
    public func clamp(_ offset: Int) -> Int {
        var value = max(0, min(offset, length))
        if value > 0, value < length {
            let before = units[value - 1]
            let after = units[value]
            let splitsSurrogate = UTF16.isLeadSurrogate(before) && UTF16.isTrailSurrogate(after)
            let splitsCRLF = before == 0x0D && after == 0x0A
            if splitsSurrogate || splitsCRLF { value -= 1 }
        }
        return value
    }

    /// Clamps an `NSRange` so it lies fully inside the text and starts and ends on safe boundaries.
    public func clamp(_ range: NSRange) -> NSRange {
        guard range.location != NSNotFound else { return NSRange(location: clamp(length), length: 0) }
        let start = clamp(range.location)
        guard range.length > 0 else { return NSRange(location: start, length: 0) }
        // Guard against overflow from huge locations or lengths.
        let (rawEnd, overflow) = range.location.addingReportingOverflow(range.length)
        let end = max(start, clamp(overflow ? length : rawEnd))
        return NSRange(location: start, length: end - start)
    }

    /// The zero-based line containing `offset` (clamped).
    public func line(containing offset: Int) -> Int {
        let target = clamp(offset)
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= target { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// UTF-16 range of a line's content, excluding its line terminator. Out-of-range lines clamp.
    public func contentRange(ofLine line: Int) -> NSRange {
        let clampedLine = max(0, min(line, lineStarts.count - 1))
        let start = lineStarts[clampedLine]
        var end = clampedLine + 1 < lineStarts.count ? lineStarts[clampedLine + 1] : length
        while end > start, units[end - 1] == 0x0A || units[end - 1] == 0x0D { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    // MARK: - Positions

    public func position(at offset: Int) -> TextPosition {
        let target = clamp(offset)
        let line = line(containing: target)
        return TextPosition(line: line, character: target - lineStarts[line])
    }

    /// Offset of a position. A line past the end clamps to the end of the text;
    /// a column past the end of its line clamps to the end of that line.
    public func offset(of position: TextPosition) -> Int {
        if position.line < 0 { return 0 }
        if position.line >= lineStarts.count { return length }
        let content = contentRange(ofLine: position.line)
        let column = max(0, min(position.character, content.length))
        return clamp(content.location + column)
    }

    public func nsRange(of range: TextSpan) -> NSRange {
        let start = offset(of: range.start)
        let end = max(start, offset(of: range.end))
        return NSRange(location: start, length: end - start)
    }

    public func textSpan(of range: NSRange) -> TextSpan {
        let safe = clamp(range)
        return TextSpan(start: position(at: safe.location), end: position(at: safe.location + safe.length))
    }
}

public extension NSString {
    /// Clamps `range` to this string's bounds (no boundary snapping). Use when no `LineIndex` is at hand.
    func ulnaClamp(_ range: NSRange) -> NSRange {
        guard range.location != NSNotFound else { return NSRange(location: length, length: 0) }
        let start = max(0, min(range.location, length))
        guard range.length > 0 else { return NSRange(location: start, length: 0) }
        let (rawEnd, overflow) = range.location.addingReportingOverflow(range.length)
        let end = max(start, min(overflow ? length : rawEnd, length))
        return NSRange(location: start, length: end - start)
    }

    /// `substring(with:)` that can never throw an out-of-range exception.
    func ulnaSubstring(with range: NSRange) -> String {
        substring(with: ulnaClamp(range))
    }
}
