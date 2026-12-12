//
//  FuzzyMatcher.swift
//  Ported from CodeEdit (Features/Editor/Suggestions/FuzzyMatcher.swift).
//  Copyright (c) 2022 CodeEdit. MIT License: see THIRD_PARTY_NOTICES.md.
//
//  Changes for Ulna: public API, match positions for highlighting, path scoring for quick open.
//

import Foundation

/// Scores how well a typed pattern matches a candidate word, in the spirit of VS Code's `fuzzyScore`.
///
/// The pattern must appear in the word as a subsequence (case insensitive). Matches score higher when they
/// start at the beginning of the word, land on word boundaries (`camelCase` humps, after `_`, `-`, `.`),
/// are consecutive, and agree in case. For example `gtU` finds `getUser`, and `fb` finds `foo_bar`.
public enum FuzzyMatcher {
    public static let maxWordLength = 256
    public static let maxPatternLength = 64
    private static let impossible = Int.min / 2

    /// - Returns: `nil` when the pattern doesn't match, otherwise a score where higher is better.
    ///   An empty pattern matches everything with a score of `0`.
    public static func score(pattern: String, in word: String) -> Int? {
        match(pattern: pattern, in: word, wantPositions: false)?.score
    }

    /// Score plus the UTF-8 byte offsets the best match lands on (empty unless `wantPositions`).
    static func match(pattern: String, in word: String, wantPositions: Bool) -> (score: Int, positions: [Int])? {
        let patternBytes = Array(pattern.utf8)
        let wordBytes = Array(word.utf8)
        guard !patternBytes.isEmpty else { return (0, []) }
        guard patternBytes.count <= wordBytes.count,
              wordBytes.count <= maxWordLength,
              patternBytes.count <= maxPatternLength else { return nil }

        let loweredPattern = patternBytes.map(lowered)
        let loweredWord = wordBytes.map(lowered)
        guard isSubsequence(loweredPattern, of: loweredWord) else { return nil }

        let boundaries = (0..<wordBytes.count).map { isBoundary(wordBytes, $0) }
        var previous = [Int](repeating: impossible, count: wordBytes.count)
        var current = previous
        // Back-pointers (row-major) so the highlighted letters are the ones the score actually counted.
        var from = wantPositions ? [Int](repeating: -1, count: loweredPattern.count * wordBytes.count) : []

        for row in 0..<loweredPattern.count {
            for column in 0..<current.count { current[column] = impossible }
            for column in row..<wordBytes.count where loweredWord[column] == loweredPattern[row] {
                var local = 1
                if patternBytes[row] == wordBytes[column] { local += 4 }
                if boundaries[column] { local += 8 }

                if row == 0 {
                    // Matches near the start of the word are worth more than ones buried inside it.
                    let leadingPenalty = boundaries[column] ? min(column, 3) : min(column * 2, 12)
                    current[column] = local + (column == 0 ? 10 : 0) - leadingPenalty
                    continue
                }

                var best = impossible
                var bestBefore = -1
                for before in (row - 1)..<column where previous[before] > impossible {
                    let link = before == column - 1 ? 7 : -(3 + min(column - before - 1, 5))
                    if previous[before] + link > best {
                        best = previous[before] + link
                        bestBefore = before
                    }
                }
                if best > impossible {
                    current[column] = best + local
                    if wantPositions { from[row * wordBytes.count + column] = bestBefore }
                }
            }
            swap(&previous, &current)
        }

        guard let best = previous.max(), best > impossible else { return nil }
        let total = best + wholeWordBonus(loweredPattern, patternBytes, loweredWord, wordBytes)
        guard wantPositions, var column = previous.firstIndex(of: best) else { return (total, []) }
        var positions = [column]
        for row in stride(from: loweredPattern.count - 1, to: 0, by: -1) {
            column = from[row * wordBytes.count + column]
            guard column >= 0 else { return (total, []) }
            positions.append(column)
        }
        return (total, positions.reversed())
    }

    /// Scores a relative path for quick open: the file name counts most, the directory adds a little.
    public static func scorePath(pattern: String, relativePath: String) -> Int? {
        let trimmed = pattern.replacingOccurrences(of: " ", with: "")
        guard !trimmed.isEmpty else { return 0 }
        let name = (relativePath as NSString).lastPathComponent
        if let nameScore = score(pattern: trimmed, in: name) {
            return nameScore * 2 - min(relativePath.count / 8, 20)
        }
        let tail = String(relativePath.suffix(maxWordLength))
        guard let pathScore = score(pattern: trimmed, in: tail) else { return nil }
        return pathScore - min(relativePath.count / 4, 40)
    }

    /// Indices (in `Character`s) of the best match, for bold highlighting in lists. Matches the letters the
    /// score rewarded (word starts, humps), not just the first occurrences.
    public static func matchedIndices(pattern: String, in word: String) -> [Int] {
        guard !pattern.isEmpty else { return [] }
        if let bytes = match(pattern: pattern, in: word, wantPositions: true)?.positions, !bytes.isEmpty {
            var characterAt: [Int: Int] = [:]
            var offset = 0
            for (index, character) in word.enumerated() {
                characterAt[offset] = index
                offset += String(character).utf8.count
            }
            let mapped = bytes.compactMap { characterAt[$0] }
            if mapped.count == bytes.count { return mapped }
        }
        return greedyIndices(pattern: pattern, in: word)
    }

    private static func greedyIndices(pattern: String, in word: String) -> [Int] {
        let pattern = Array(pattern.lowercased())
        var result: [Int] = []
        var patternIndex = 0
        for (index, character) in word.enumerated() where patternIndex < pattern.count {
            if character.lowercased() == String(pattern[patternIndex]) {
                result.append(index)
                patternIndex += 1
            }
        }
        return patternIndex == pattern.count ? result : []
    }

    // MARK: - Helpers

    private static func wholeWordBonus(
        _ loweredPattern: [UInt8],
        _ pattern: [UInt8],
        _ loweredWord: [UInt8],
        _ word: [UInt8]
    ) -> Int {
        guard loweredWord.starts(with: loweredPattern) else { return 0 }
        var bonus = 20
        if word.starts(with: pattern) { bonus += 10 }
        if loweredPattern.count == loweredWord.count { bonus += 20 }
        return bonus
    }

    private static func isSubsequence(_ pattern: [UInt8], of word: [UInt8]) -> Bool {
        var index = 0
        for byte in word where index < pattern.count && byte == pattern[index] { index += 1 }
        return index == pattern.count
    }

    private static func lowered(_ byte: UInt8) -> UInt8 {
        (65...90).contains(byte) ? byte + 32 : byte
    }

    private static func isUpper(_ byte: UInt8) -> Bool { (65...90).contains(byte) }
    private static func isLower(_ byte: UInt8) -> Bool { (97...122).contains(byte) }
    private static func isDigit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    /// The start of a word, a `camelCase` hump, or the character after a separator.
    private static func isBoundary(_ word: [UInt8], _ index: Int) -> Bool {
        if index == 0 { return true }
        let previous = word[index - 1]
        let current = word[index]
        if [UInt8(ascii: "_"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "$"), UInt8(ascii: " "), UInt8(ascii: "/")]
            .contains(previous) { return true }
        if isLower(previous) && isUpper(current) { return true }
        if isDigit(previous) && !isDigit(current) { return true }
        // `HTMLParser`: the `P` after an acronym starts a new word.
        if isUpper(previous) && isUpper(current), index + 1 < word.count, isLower(word[index + 1]) { return true }
        return false
    }
}
