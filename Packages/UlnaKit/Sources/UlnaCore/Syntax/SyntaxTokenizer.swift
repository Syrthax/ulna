// One state machine; splitting it would scatter the shared cursor logic.
// swiftlint:disable file_length type_body_length
import Foundation

/// A coloured run inside one line (offsets are UTF-16, relative to the line start).
public struct SyntaxToken: Equatable, Sendable {
    public var start: Int
    public var length: Int
    public var kind: TokenKind

    public init(start: Int, length: Int, kind: TokenKind) {
        self.start = start
        self.length = length
        self.kind = kind
    }
}

/// Lexer state carried from the end of one line to the start of the next (open comments, strings, HTML tags).
/// Small and `Hashable`, so the editor stores one per line and re-lexes only from the edited line onward.
public struct LexState: Hashable, Sendable {
    public enum Mode: UInt8, Sendable { case code, blockComment, string, htmlText, htmlTag, htmlComment, fence }
    public enum Embed: UInt8, Sendable { case none, script, style }

    public var mode: Mode
    var delimiter: UInt16 = 0
    var triple = false
    var embed: Embed = .none
    /// Inside `<script …` / `<style …`: switch language when the tag closes.
    var pendingEmbed: Embed = .none
    /// CSS: inside `{ }` (properties) rather than selectors.
    var braceDepth: UInt8 = 0

    public init(mode: Mode) { self.mode = mode }

    public static func initial(for grammar: SyntaxGrammar) -> LexState {
        LexState(mode: grammar.kind == .html ? .htmlText : .code)
    }
}

/// Tokenizes one line at a time. Total: every path advances, indexes are bounds-checked, nothing throws.
public struct SyntaxTokenizer: Sendable {
    public let grammar: SyntaxGrammar
    private let scriptGrammar = SyntaxGrammar.javascript
    private let styleGrammar = SyntaxGrammar.css

    public init(grammar: SyntaxGrammar) { self.grammar = grammar }
    public init(language: LanguageID) { self.grammar = .for(language) }

    public var isPlain: Bool { grammar.kind == .plain }

    /// Tokens for `line` (without its line break), updating `state` to the state at the end of the line.
    public func tokenize(_ line: [UInt16], state: inout LexState) -> [SyntaxToken] {
        var lexer = LineLexer(chars: line, state: state)
        switch grammar.kind {
        case .plain: return []
        case .code: lexer.lexCode(grammar, until: nil)
        case .css: lexer.lexCSS(grammar, until: nil)
        case .markdown: lexer.lexMarkdown()
        case .html: lexer.lexHTML(script: scriptGrammar, style: styleGrammar)
        }
        state = lexer.state
        return lexer.tokens
    }

    /// Convenience for tests and small strings.
    public func tokenize(_ text: String) -> [[SyntaxToken]] {
        var state = LexState.initial(for: grammar)
        return text.components(separatedBy: "\n").map { tokenize(Array($0.utf16), state: &state) }
    }
}

// MARK: - Line lexer

private let space: UInt16 = 0x20, tab: UInt16 = 0x09, quote: UInt16 = 0x22, backslash: UInt16 = 0x5C
private let slash: UInt16 = 0x2F, star: UInt16 = 0x2A, lessThan: UInt16 = 0x3C, greaterThan: UInt16 = 0x3E
private let openParen: UInt16 = 0x28, dot: UInt16 = 0x2E, colon: UInt16 = 0x3A, equals: UInt16 = 0x3D
private let hashChar: UInt16 = 0x23, dollar: UInt16 = 0x24, at: UInt16 = 0x40, underscore: UInt16 = 0x5F
private let openBrace: UInt16 = 0x7B, closeBrace: UInt16 = 0x7D, ampersand: UInt16 = 0x26, semicolon: UInt16 = 0x3B
private let bang: UInt16 = 0x21, dash: UInt16 = 0x2D, openBracket: UInt16 = 0x5B, closeBracket: UInt16 = 0x5D
private let backtick: UInt16 = 0x60

private func isDigit(_ char: UInt16) -> Bool { char >= 0x30 && char <= 0x39 }
private func isLetter(_ char: UInt16) -> Bool {
    (char >= 0x41 && char <= 0x5A) || (char >= 0x61 && char <= 0x7A) || char == underscore || char >= 0x80
}
private func isIdentifier(_ char: UInt16) -> Bool { isLetter(char) || isDigit(char) }
private func isSpace(_ char: UInt16) -> Bool { char == space || char == tab || char == 0x0D }
private func lower(_ char: UInt16) -> UInt16 { (char >= 0x41 && char <= 0x5A) ? char + 32 : char }

private struct LineLexer {
    let chars: [UInt16]
    var state: LexState
    var tokens: [SyntaxToken] = []
    var index = 0
    /// Last keyword seen, for "class Foo" / "func bar".
    var previousWord = ""

    init(chars: [UInt16], state: LexState) {
        self.chars = chars
        self.state = state
    }

    var count: Int { chars.count }

    func char(_ offset: Int) -> UInt16 {
        let position = index + offset
        return position >= 0 && position < chars.count ? chars[position] : 0
    }

    mutating func emit(_ start: Int, _ end: Int, _ kind: TokenKind) {
        let end = min(end, chars.count)
        guard end > start else { return }
        if let last = tokens.last, last.kind == kind, last.start + last.length == start {
            tokens[tokens.count - 1].length += end - start
        } else {
            tokens.append(SyntaxToken(start: start, length: end - start, kind: kind))
        }
    }

    func matches(_ pattern: [UInt16], at position: Int, caseInsensitive: Bool = false) -> Bool {
        guard !pattern.isEmpty, position >= 0, position + pattern.count <= chars.count else { return false }
        for (offset, expected) in pattern.enumerated() {
            let actual = chars[position + offset]
            if caseInsensitive ? lower(actual) != lower(expected) : actual != expected { return false }
        }
        return true
    }

    func find(_ pattern: [UInt16], from start: Int) -> Int? {
        guard !pattern.isEmpty, start <= chars.count - pattern.count else { return nil }
        var position = max(start, 0)
        while position <= chars.count - pattern.count {
            if matches(pattern, at: position) { return position }
            position += 1
        }
        return nil
    }

    func nextNonSpace(from position: Int) -> UInt16 {
        var cursor = position
        while cursor < chars.count, isSpace(chars[cursor]) { cursor += 1 }
        return cursor < chars.count ? chars[cursor] : 0
    }

    func previousNonSpace(before position: Int) -> UInt16 {
        var cursor = position - 1
        while cursor >= 0, isSpace(chars[cursor]) { cursor -= 1 }
        return cursor >= 0 ? chars[cursor] : 0
    }

    func onlySpaceBefore(_ position: Int) -> Bool {
        chars[..<min(position, chars.count)].allSatisfy(isSpace)
    }

    func word(_ start: Int, _ end: Int) -> String {
        String(decoding: chars[start..<end], as: UTF16.self)
    }

    // MARK: Code

    /// Lexes C-like / scripting code. With `terminator` (embedded `<script>`), stops before it and returns true.
    @discardableResult
    mutating func lexCode(_ grammar: SyntaxGrammar, until terminator: [UInt16]?) -> Bool {
        if grammar.lineKeys { lexLineKey() }
        while index < count {
            switch state.mode {
            case .blockComment: lexBlockComment(grammar)
            case .string: lexString(grammar)
            default:
                if let terminator, matches(terminator, at: index, caseInsensitive: true) { return true }
                lexCodeToken(grammar)
            }
        }
        // Single-line strings end with the line.
        if state.mode == .string, !state.triple, !grammar.multilineQuotes.contains(state.delimiter) {
            endString(.code)
        }
        return false
    }

    /// Leaves a string and clears its details, so equal states really mean "same situation" (the incremental
    /// highlighter relies on state equality to know when it can stop re-lexing).
    mutating func endString(_ mode: LexState.Mode) {
        state.mode = mode
        state.delimiter = 0
        state.triple = false
    }

    mutating func lexBlockComment(_ grammar: SyntaxGrammar) {
        let close = grammar.blockComment?.close ?? SyntaxGrammar.cBlock.close
        if let end = find(close, from: index) {
            emit(index, end + close.count, .comment)
            index = end + close.count
            state.mode = .code
        } else {
            emit(index, count, .comment)
            index = count
        }
    }

    mutating func lexString(_ grammar: SyntaxGrammar) {
        let start = index
        while index < count {
            let current = chars[index]
            if current == backslash {
                emit(start, index, .string)
                emit(index, index + 2, .escape)
                index += 2
                return
            }
            if current == state.delimiter {
                if state.triple {
                    if char(1) == current && char(2) == current {
                        index += 3
                        emit(start, index, .string)
                        endString(.code)
                        return
                    }
                } else {
                    index += 1
                    let isKey = grammar.quotedKeys && nextNonSpace(from: index) == colon
                    emit(start, index, isKey ? .property : .string)
                    if isKey { markKeyQuote(before: start) }
                    endString(.code)
                    return
                }
            }
            index += 1
        }
        emit(start, count, .string)
    }

    /// A JSON key's opening quote was emitted as a string before we knew it was a key.
    mutating func markKeyQuote(before start: Int) {
        guard tokens.count >= 2 else { return }
        let opening = tokens[tokens.count - 2]
        guard opening.kind == .string, opening.start + opening.length == start, opening.length == 1 else { return }
        let key = tokens.removeLast()
        tokens[tokens.count - 1] = SyntaxToken(start: opening.start, length: opening.length + key.length, kind: .property)
    }

    mutating func lexCodeToken(_ grammar: SyntaxGrammar) {
        let current = chars[index]
        if isSpace(current) { index += 1; return }
        // "class Foo" / "new Foo": only the word right after the keyword counts.
        if !isLetter(current), current != dollar { previousWord = "" }
        for prefix in grammar.lineComments where matches(prefix, at: index) {
            // Shell-style `#` only starts a comment at a word boundary (not in `$#` or `a#b`).
            if prefix == SyntaxGrammar.hash, index > 0, !isSpace(chars[index - 1]) { continue }
            emit(index, count, .comment)
            index = count
            return
        }
        if let block = grammar.blockComment, matches(block.open, at: index) {
            emit(index, index + block.open.count, .comment)
            index += block.open.count
            state.mode = .blockComment
            return
        }
        if grammar.preprocessor, current == hashChar, onlySpaceBefore(index) { lexPreprocessor(); return }
        if grammar.quotes.contains(current) {
            state.mode = .string
            state.delimiter = current
            state.triple = grammar.tripleQuotes && char(1) == current && char(2) == current
            let start = index
            index += state.triple ? 3 : 1
            emit(start, index, .string)
            return
        }
        if isDigit(current) || (current == dot && isDigit(char(1))) { lexNumber(); return }
        if current == at, isLetter(char(1)) { lexDecorator(); return }
        if current == dollar, grammar.dollarVariables { lexDollar(); return }
        if isLetter(current) || (current == dollar && grammar.colorVariables) { lexWord(grammar); return }
        if current == slash, grammar.regexLiterals, startsRegex() { lexRegex(); return }
        index += 1
    }

    mutating func lexPreprocessor() {
        let start = index
        index += 1
        while index < count, isSpace(chars[index]) { index += 1 }
        while index < count, isIdentifier(chars[index]) { index += 1 }
        emit(start, index, .preprocessor)
        let directive = word(start, index).replacingOccurrences(of: " ", with: "")
        if directive == "#include" || directive == "#import" {
            while index < count, isSpace(chars[index]) { index += 1 }
            if index < count, chars[index] == lessThan {
                let open = index
                while index < count, chars[index] != greaterThan { index += 1 }
                index = min(index + 1, count)
                emit(open, index, .string)
            }
        }
    }

    mutating func lexNumber() {
        let start = index
        index += 1
        while index < count {
            let current = chars[index]
            let exponentSign = (current == 0x2B || current == dash) && (lower(chars[index - 1]) == 0x65)
                && !matches([0x30, 0x78], at: start, caseInsensitive: true)
            if isIdentifier(current) || current == dot && isDigit(char(1)) || exponentSign {
                index += 1
            } else {
                break
            }
        }
        emit(start, index, .number)
    }

    mutating func lexDecorator() {
        let start = index
        index += 1
        while index < count, isIdentifier(chars[index]) || chars[index] == dot { index += 1 }
        emit(start, index, .function)
    }

    mutating func lexDollar() {
        let start = index
        index += 1
        if index < count, chars[index] == openBrace {
            while index < count, chars[index] != closeBrace { index += 1 }
            index = min(index + 1, count)
        } else if index < count, chars[index] == openParen {
            while index < count, chars[index] != 0x29 { index += 1 }
            index = min(index + 1, count)
        } else {
            while index < count, isIdentifier(chars[index]) { index += 1 }
            if index == start + 1, index < count { index += 1 } // $1, $?, $@
        }
        emit(start, index, .variable)
    }

    mutating func lexWord(_ grammar: SyntaxGrammar) {
        let start = index
        index += 1
        while index < count, isIdentifier(chars[index]) || chars[index] == dollar { index += 1 }
        let text = word(start, index)
        let key = grammar.caseInsensitive ? text.lowercased() : text
        let introducedBy = previousWord
        previousWord = ""
        let afterDot = previousNonSpace(before: start) == dot && !(start >= 2 && chars[start - 2] == dot)
        let isCall = nextNonSpace(from: index) == openParen

        let kind: TokenKind?
        if grammar.control.contains(key), !afterDot {
            kind = .control
            previousWord = key
        } else if grammar.keywords.contains(key), !afterDot {
            kind = .keyword
            previousWord = key
        } else if grammar.constants.contains(key) {
            kind = .constant
        } else if grammar.functionIntroducers.contains(introducedBy) || isCall {
            kind = .function
        } else if grammar.typeIntroducers.contains(introducedBy) {
            kind = .type
        } else if afterDot {
            kind = .property
        } else if grammar.capitalizedTypes, isUpper(chars[start]), text.contains(where: \.isLowercase) {
            kind = .type
        } else if text.count > 1, isUpper(chars[start]), !text.contains(where: \.isLowercase),
                  grammar.capitalizedTypes || grammar.colorVariables {
            kind = .constantName
        } else {
            kind = grammar.colorVariables ? .variable : nil
        }
        if let kind { emit(start, index, kind) }
    }

    func isUpper(_ char: UInt16) -> Bool { char >= 0x41 && char <= 0x5A }

    /// `/` starts a regex after an operator or at the start, not after a value (`a / b`).
    func startsRegex() -> Bool {
        guard char(1) != slash, char(1) != star else { return false }
        let previous = previousNonSpace(before: index)
        return previous == 0 || Self.regexPrefixes.contains(previous)
    }

    static let regexPrefixes = Set("(,=:[!&|?{};+-*%<>~^".utf16)

    mutating func lexRegex() {
        let start = index
        index += 1
        var inClass = false
        while index < count {
            let current = chars[index]
            if current == backslash { index += 2; continue }
            if current == openBracket { inClass = true } else if current == closeBracket { inClass = false }
            index += 1
            if current == slash, !inClass { break }
        }
        index = min(index, count)
        while index < count, isLetter(chars[index]) { index += 1 } // flags
        emit(start, index, .regex)
    }

    /// YAML / TOML / Makefile: a leading `key:` or `key =` is a key; `[section]` is a header.
    mutating func lexLineKey() {
        var cursor = 0
        while cursor < count, isSpace(chars[cursor]) { cursor += 1 }
        if cursor < count, chars[cursor] == dash, cursor + 1 < count, isSpace(chars[cursor + 1]) { cursor += 2 }
        while cursor < count, isSpace(chars[cursor]) { cursor += 1 }
        let start = cursor
        if cursor < count, chars[cursor] == openBracket {
            if let end = find([closeBracket], from: cursor) {
                emit(start, end + 1, .tag)
                index = end + 1
            }
            return
        }
        while cursor < count, isIdentifier(chars[cursor]) || chars[cursor] == dash || chars[cursor] == dot
            || chars[cursor] == 0x2F {
            cursor += 1
        }
        guard cursor > start else { return }
        var after = cursor
        while after < count, isSpace(chars[after]) { after += 1 }
        let isEquals = after < count && chars[after] == equals && !(after + 1 < count && chars[after + 1] == equals)
        if after < count, chars[after] == colon || isEquals {
            emit(start, cursor, .tag)
            index = cursor
        }
    }

    // MARK: CSS

    @discardableResult
    mutating func lexCSS(_ grammar: SyntaxGrammar, until terminator: [UInt16]?) -> Bool {
        while index < count {
            if state.mode == .blockComment { lexBlockComment(grammar); continue }
            if state.mode == .string { lexString(grammar); continue }
            if let terminator, matches(terminator, at: index, caseInsensitive: true) { return true }
            let current = chars[index]
            if let block = grammar.blockComment, matches(block.open, at: index) {
                emit(index, index + 2, .comment)
                index += 2
                state.mode = .blockComment
            } else if grammar.lineComments.contains(where: { matches($0, at: index) }), char(-1) != colon {
                emit(index, count, .comment)
                index = count
            } else if current == quote || current == 0x27 {
                state.mode = .string
                state.delimiter = current
                state.triple = false
                emit(index, index + 1, .string)
                index += 1
            } else if current == openBrace {
                state.braceDepth = min(state.braceDepth + 1, 200)
                index += 1
            } else if current == closeBrace {
                state.braceDepth = state.braceDepth > 0 ? state.braceDepth - 1 : 0
                index += 1
            } else if current == at {
                let start = index
                index += 1
                while index < count, isIdentifier(chars[index]) || chars[index] == dash { index += 1 }
                emit(start, index, .control)
            } else if state.braceDepth > 0 {
                lexCSSDeclaration()
            } else {
                lexCSSSelector()
            }
        }
        if state.mode == .string { endString(.code) }
        return false
    }

    mutating func lexCSSDeclaration() {
        let current = chars[index]
        let start = index
        if isDigit(current) || (current == dot && isDigit(char(1))) || (current == dash && isDigit(char(1))) {
            index += 1
            while index < count, isIdentifier(chars[index]) || chars[index] == dot || chars[index] == 0x25 { index += 1 }
            emit(start, index, .number)
        } else if current == hashChar {
            index += 1
            while index < count, isIdentifier(chars[index]) { index += 1 }
            emit(start, index, .number)
        } else if isLetter(current) || current == dash {
            while index < count, isIdentifier(chars[index]) || chars[index] == dash { index += 1 }
            let next = nextNonSpace(from: index)
            // Nested selectors in SCSS look like properties until a `{`; `name:` is a property, `name(` a function.
            emit(start, index, next == colon ? .property : next == openParen ? .function : .string)
        } else if current == bang {
            index += 1
            while index < count, isLetter(chars[index]) { index += 1 }
            emit(start, index, .control)
        } else {
            index += 1
        }
    }

    mutating func lexCSSSelector() {
        let current = chars[index]
        let start = index
        if current == dot || current == hashChar || isLetter(current) || current == ampersand || current == star {
            index += 1
            while index < count, isIdentifier(chars[index]) || chars[index] == dash { index += 1 }
            emit(start, index, .selector)
        } else if current == colon {
            index += 1
            while index < count, chars[index] == colon || isIdentifier(chars[index]) || chars[index] == dash { index += 1 }
            emit(start, index, .selector)
        } else {
            index += 1
        }
    }

    // MARK: HTML

    static let scriptClose = Array("</script".utf16)
    static let styleClose = Array("</style".utf16)
    static let commentOpen = Array("<!--".utf16)
    static let commentClose = Array("-->".utf16)

    mutating func lexHTML(script: SyntaxGrammar, style: SyntaxGrammar) {
        while index < count {
            switch state.embed {
            case .script:
                if lexCode(script, until: Self.scriptClose) { leaveEmbed() }
                continue
            case .style:
                if lexCSS(style, until: Self.styleClose) { leaveEmbed() }
                continue
            case .none:
                break
            }
            switch state.mode {
            case .htmlComment:
                if let end = find(Self.commentClose, from: index) {
                    emit(index, end + 3, .comment)
                    index = end + 3
                    state.mode = .htmlText
                } else {
                    emit(index, count, .comment)
                    index = count
                }
            case .htmlTag: lexTagInterior()
            case .string: lexAttributeValue()
            default: lexHTMLText()
            }
        }
    }

    mutating func leaveEmbed() {
        state.embed = .none
        state.mode = .htmlText
        previousWord = ""
    }

    mutating func lexHTMLText() {
        let current = chars[index]
        if matches(Self.commentOpen, at: index) {
            emit(index, index + 4, .comment)
            index += 4
            state.mode = .htmlComment
        } else if current == lessThan, isLetter(char(1)) || char(1) == slash || char(1) == bang || char(1) == 0x3F {
            let start = index
            index += char(1) == slash ? 2 : 1
            emit(start, index, .punctuation)
            let nameStart = index
            while index < count, isIdentifier(chars[index]) || chars[index] == dash || chars[index] == colon
                || chars[index] == bang || chars[index] == 0x3F { index += 1 }
            emit(nameStart, index, .tag)
            let name = word(nameStart, index).lowercased()
            let closing = chars[start + 1] == slash
            state.pendingEmbed = closing ? .none : name == "script" ? .script : name == "style" ? .style : .none
            state.mode = .htmlTag
        } else if current == ampersand, let end = find([semicolon], from: index), end - index < 12 {
            emit(index, end + 1, .escape)
            index = end + 1
        } else {
            index += 1
        }
    }

    mutating func lexTagInterior() {
        let current = chars[index]
        if isSpace(current) {
            index += 1
        } else if current == greaterThan || ((current == slash || current == 0x3F) && char(1) == greaterThan) {
            let start = index
            index += current == greaterThan ? 1 : 2
            emit(start, index, .punctuation)
            state.mode = .htmlText
            if current == greaterThan, state.pendingEmbed != .none {
                state.embed = state.pendingEmbed
                state.mode = .code
            }
            state.pendingEmbed = .none
        } else if current == quote || current == 0x27 {
            state.mode = .string
            state.delimiter = current
            emit(index, index + 1, .string)
            index += 1
        } else if current == equals {
            index += 1
        } else if isLetter(current) || current == dash || current == colon || current == at {
            let start = index
            while index < count, isIdentifier(chars[index]) || chars[index] == dash || chars[index] == colon
                || chars[index] == at || chars[index] == dot { index += 1 }
            let afterEquals = previousNonSpace(before: start) == equals
            emit(start, index, afterEquals ? .string : .attribute)
        } else {
            index += 1
        }
    }

    mutating func lexAttributeValue() {
        if let end = find([state.delimiter], from: index) {
            emit(index, end + 1, .string)
            index = end + 1
            endString(.htmlTag)
        } else {
            emit(index, count, .string)
            index = count
        }
    }

    // MARK: Markdown

    static let fence = Array("```".utf16)
    static let tildeFence = Array("~~~".utf16)

    mutating func lexMarkdown() {
        var cursor = 0
        while cursor < count, isSpace(chars[cursor]) { cursor += 1 }
        if matches(Self.fence, at: cursor) || matches(Self.tildeFence, at: cursor) {
            emit(0, count, .comment)
            state.mode = state.mode == .fence ? .code : .fence
            index = count
            return
        }
        if state.mode == .fence {
            emit(0, count, .string)
            index = count
            return
        }
        if cursor < count, chars[cursor] == hashChar {
            emit(0, count, .heading)
            index = count
            return
        }
        if cursor < count, chars[cursor] == greaterThan {
            emit(0, count, .comment)
            index = count
            return
        }
        if cursor + 1 < count, chars[cursor] == dash || chars[cursor] == star || chars[cursor] == 0x2B,
           isSpace(chars[cursor + 1]) {
            emit(cursor, cursor + 1, .keyword)
        }
        index = cursor
        while index < count { lexMarkdownInline() }
    }

    mutating func lexMarkdownInline() {
        let current = chars[index]
        if current == backtick, let end = find([backtick], from: index + 1) {
            emit(index, end + 1, .string)
            index = end + 1
        } else if current == openBracket, let close = find([closeBracket], from: index + 1),
                  close + 1 < count, chars[close + 1] == openParen, let end = find([0x29], from: close + 1) {
            emit(index, close + 1, .link)
            emit(close + 1, end + 1, .string)
            index = end + 1
        } else if current == star || current == underscore, char(1) == current,
                  let end = find([current, current], from: index + 2) {
            emit(index, end + 2, .keyword)
            index = end + 2
        } else {
            index += 1
        }
    }
}
// swiftlint:enable file_length type_body_length
