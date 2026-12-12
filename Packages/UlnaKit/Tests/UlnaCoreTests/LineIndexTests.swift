import Foundation
import Testing
@testable import UlnaCore

struct LineIndexTests {
    @Test func linesAndPositions() {
        let index = LineIndex("ab\ncd\r\nef\rg")
        #expect(index.lineStarts == [0, 3, 7, 10])
        #expect(index.position(at: 4) == TextPosition(line: 1, character: 1))
        #expect(index.offset(of: TextPosition(line: 2, character: 1)) == 8)
        #expect(index.contentRange(ofLine: 1) == NSRange(location: 3, length: 2))
    }

    @Test func emptyText() {
        let index = LineIndex("")
        #expect(index.lineCount == 1)
        #expect(index.clamp(NSRange(location: 5, length: 9)) == NSRange(location: 0, length: 0))
        #expect(index.position(at: 100) == TextPosition(line: 0, character: 0))
        #expect(index.offset(of: TextPosition(line: 9, character: 9)) == 0)
    }

    @Test func columnsClampToLineEnd() {
        let index = LineIndex("abc\ndef")
        #expect(index.offset(of: TextPosition(line: 0, character: 99)) == 3)
        #expect(index.offset(of: TextPosition(line: 99, character: 0)) == 7)
        #expect(index.offset(of: TextPosition(line: -1, character: 3)) == 0)
    }

    @Test func neverSplitsSurrogatePairOrCRLF() {
        let index = LineIndex("a😀b\r\nc")
        // "😀" occupies offsets 1–2; offset 2 is its midpoint.
        #expect(index.clamp(2) == 1)
        // "\r\n" at 4–5; offset 5 is its midpoint.
        #expect(index.clamp(5) == 4)
    }

    @Test func hostileRanges() {
        let index = LineIndex("hello")
        #expect(index.clamp(NSRange(location: NSNotFound, length: 0)) == NSRange(location: 5, length: 0))
        #expect(index.clamp(NSRange(location: 3, length: Int.max)) == NSRange(location: 3, length: 2))
        #expect(index.clamp(NSRange(location: Int.max, length: Int.max)) == NSRange(location: 5, length: 0))
        #expect(index.clamp(NSRange(location: -4, length: 2)) == NSRange(location: 0, length: 0))
        #expect(index.clamp(NSRange(location: 2, length: -3)) == NSRange(location: 2, length: 0))
        let ns = "hello" as NSString
        #expect(ns.ulnaSubstring(with: NSRange(location: 3, length: 100)) == "lo")
    }

    /// Random text and random (often invalid) input must always produce ranges NSString accepts.
    @Test func fuzzClampAlwaysValidForNSString() {
        var generator = SplitMix64(seed: 0xC0DE)
        let alphabet: [String] = ["a", "b", " ", "\n", "\r", "\r\n", "😀", "é", "\t", "中"]
        for _ in 0..<500 {
            let length = Int(generator.next() % 60)
            let text = (0..<length).map { _ in alphabet[Int(generator.next() % UInt64(alphabet.count))] }.joined()
            let ns = text as NSString
            let index = LineIndex(ns)
            #expect(index.length == ns.length)
            for _ in 0..<40 {
                let location = Int(Int64(bitPattern: generator.next()) % 200) - 50
                let span = Int(Int64(bitPattern: generator.next()) % 200) - 50
                let range = index.clamp(NSRange(location: location, length: span))
                #expect(range.location >= 0 && range.location + range.length <= ns.length)
                _ = ns.substring(with: range) // would raise if invalid
                let round = index.nsRange(of: index.textSpan(of: range))
                #expect(round == range)
            }
        }
    }
}

/// Small deterministic PRNG so fuzz failures are reproducible.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@Suite("LineIndex incremental")
struct LineIndexIncrementalTests {
    @Test func randomEditsMatchRebuild() {
        let alphabet: [UInt16] = [0x61, 0x62, 0x0A, 0x0D, 0x20, 0xD83D, 0xDE00]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var text = (0..<Int.random(in: 0...30, using: &generator)).map { _ in alphabet.randomElement(using: &generator) ?? 0x61 }
            var index = LineIndex(utf16: text)
            for _ in 0..<8 {
                let start = Int.random(in: 0...text.count, using: &generator)
                let end = Int.random(in: start...text.count, using: &generator)
                let replacement = (0..<Int.random(in: 0...6, using: &generator)).map { _ in alphabet.randomElement(using: &generator) ?? 0x61 }
                index.replace(NSRange(location: start, length: end - start), with: replacement)
                text.replaceSubrange(start..<end, with: replacement)
                let rebuilt = LineIndex(utf16: text)
                #expect(index.lineStarts == rebuilt.lineStarts, "text \(text)")
                #expect(index.length == rebuilt.length)
            }
        }
    }
}
