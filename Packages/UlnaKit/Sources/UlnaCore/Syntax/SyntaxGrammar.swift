import Foundation

/// What a token is, mapped to VS Code's Dark Modern / Light Modern colours by the editor.
public enum TokenKind: UInt8, Sendable, CaseIterable {
    case keyword        // storage / declarations, primitive types (blue)
    case control        // if, return, import (purple)
    case type           // class and type names (teal)
    case function       // calls and declarations (yellow)
    case string
    case escape         // \n inside strings, HTML entities
    case number
    case comment
    case preprocessor   // #include, #define
    case constant       // true, false, nil
    case constantName   // ALL_CAPS identifiers
    case variable       // identifiers in languages where VS Code colours them
    case property       // .member, JSON keys, CSS properties
    case tag            // HTML/XML tag names, YAML keys
    case attribute      // HTML attributes
    case selector       // CSS selectors
    case punctuation    // < > in markup
    case regex
    case heading        // Markdown
    case link           // Markdown links
}

/// Lexical rules for one family of languages. Deliberately simple: no grammar can throw, loop or crash,
/// every rule consumes at least one character.
public struct SyntaxGrammar: Sendable {
    public enum Kind: Sendable { case code, html, css, markdown, plain }

    var kind: Kind = .code
    var keywords: Set<String> = []
    var control: Set<String> = []
    var constants: Set<String> = []
    var lineComments: [[UInt16]] = []
    var blockComment: (open: [UInt16], close: [UInt16])?
    var quotes: Set<UInt16> = [0x22, 0x27]
    /// Quotes whose strings may continue onto the next line (JS template literals).
    var multilineQuotes: Set<UInt16> = []
    /// `"""` / `'''` strings (Python, Swift, Kotlin).
    var tripleQuotes = false
    var preprocessor = false
    var capitalizedTypes = true
    var colorVariables = false
    var dollarVariables = false
    var caseInsensitive = false
    var regexLiterals = false
    /// `"key":` strings are properties (JSON).
    var quotedKeys = false
    /// `key:` / `key =` at the start of a line is a key (YAML, TOML, Makefile targets).
    var lineKeys = false
    /// Words that make the next identifier a type / function name.
    var typeIntroducers: Set<String> = ["class", "struct", "enum", "interface", "protocol", "extension", "trait",
                                        "type", "typealias", "union", "record", "object", "impl", "extends",
                                        "implements", "new", "namespace", "module"]
    var functionIntroducers: Set<String> = ["func", "function", "def", "fn", "fun"]

    public static let plain = SyntaxGrammar(kind: .plain)

    /// Keywords, control words and constants that are plain identifiers, for suggestions when no server runs.
    public var completionKeywords: [String] {
        keywords.union(control).union(constants)
            .filter { $0.count >= 2 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } }
            .sorted()
    }

    public static func `for`(_ language: LanguageID) -> SyntaxGrammar {
        switch language.rawValue {
        case "c", "objective-c": return .cFamily(cpp: false)
        case "cpp", "objective-cpp": return .cFamily(cpp: true)
        case "java", "dart": return .java
        case "csharp": return .csharp
        case "kotlin": return .kotlin
        case "swift": return .swift
        case "go": return .golang
        case "rust": return .rust
        case "javascript", "javascriptreact", "typescript", "typescriptreact": return .javascript
        case "json", "jsonc": return .json
        case "python": return .python
        case "ruby": return .ruby
        case "php": return .php
        case "shellscript", "dockerfile", "makefile", "ignore": return .shell(language.rawValue)
        case "sql": return .sql
        case "lua": return .lua
        case "yaml", "toml": return .config
        case "html", "xml", "svg", "vue", "svelte": return SyntaxGrammar(kind: .html)
        case "css", "scss", "less": return .css
        case "markdown": return SyntaxGrammar(kind: .markdown)
        default: return .plain
        }
    }

    // MARK: - Languages

    static func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }
    static let slashSlash: [UInt16] = Array("//".utf16)
    static let hash: [UInt16] = Array("#".utf16)
    static let cBlock: (open: [UInt16], close: [UInt16]) = (Array("/*".utf16), Array("*/".utf16))

    static func cFamily(cpp: Bool) -> SyntaxGrammar {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("""
            struct union enum typedef static extern const volatile register inline sizeof signed unsigned void int \
            char short long float double _Bool bool restrict size_t ssize_t uint8_t uint16_t uint32_t uint64_t \
            int8_t int16_t int32_t int64_t FILE @interface @implementation @end @property @protocol self
            """)
        grammar.control = words("if else for while do switch case default break continue return goto")
        grammar.constants = words("NULL true false nil YES NO")
        if cpp {
            grammar.keywords.formUnion(words("""
                class namespace template typename public private protected virtual override final new delete this \
                operator using friend explicit mutable constexpr consteval noexcept nullptr auto decltype \
                static_cast dynamic_cast reinterpret_cast const_cast concept requires std
                """))
            grammar.control.formUnion(words("try catch throw co_await co_return co_yield"))
            grammar.constants.insert("nullptr")
        }
        grammar.lineComments = [slashSlash]
        grammar.blockComment = cBlock
        grammar.preprocessor = true
        grammar.capitalizedTypes = cpp
        return grammar
    }

    static let java: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("""
            public private protected static final abstract class interface enum extends implements new this super \
            void int long short byte char boolean float double package synchronized volatile transient native var \
            record sealed permits non-sealed late required dynamic
            """)
        grammar.control = words("""
            if else for while do switch case default break continue return try catch finally throw throws import \
            instanceof yield assert await async
            """)
        grammar.constants = words("true false null")
        grammar.lineComments = [slashSlash]
        grammar.blockComment = cBlock
        grammar.colorVariables = true
        return grammar
    }()

    static let csharp: SyntaxGrammar = {
        var grammar = java
        grammar.keywords = words("""
            public private protected internal static readonly const class struct interface enum namespace new this \
            base void int uint long ulong short byte char bool float double decimal string object var async override \
            virtual abstract sealed partial record get set init dynamic event delegate params ref out
            """)
        grammar.control = words("""
            if else for foreach while do switch case default break continue return try catch finally throw await \
            yield in is as using lock when
            """)
        return grammar
    }()

    static let kotlin: SyntaxGrammar = {
        var grammar = java
        grammar.keywords = words("""
            fun val var class interface object data sealed open override private public protected internal abstract \
            companion enum this super typealias suspend inline lateinit const operator infix init constructor
            """)
        grammar.control = words("if else when for while do return break continue try catch finally throw import package in is as")
        grammar.tripleQuotes = true
        return grammar
    }()

    static let swift: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("""
            func var let class struct enum protocol extension init deinit self Self static private fileprivate public \
            internal open final override mutating nonmutating weak unowned lazy inout some any typealias \
            associatedtype subscript operator actor nonisolated async throws rethrows convenience required dynamic \
            indirect package isolated consuming borrowing sending
            """)
        grammar.control = words("""
            if else guard for while repeat switch case default break continue return fallthrough do try catch throw \
            defer where in import await is as
            """)
        grammar.constants = words("true false nil")
        grammar.lineComments = [slashSlash]
        grammar.blockComment = cBlock
        grammar.tripleQuotes = true
        grammar.quotes = [0x22]
        grammar.colorVariables = true
        return grammar
    }()

    static let golang: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("""
            func var const type struct interface map chan package go defer select int int8 int16 int32 int64 uint \
            uint8 uint16 uint32 uint64 uintptr string bool byte rune error float32 float64 complex64 complex128 any
            """)
        grammar.control = words("if else for range switch case default break continue return goto fallthrough import")
        grammar.constants = words("true false nil iota")
        grammar.lineComments = [slashSlash]
        grammar.blockComment = cBlock
        grammar.multilineQuotes = [0x60]
        grammar.quotes = [0x22, 0x27, 0x60]
        grammar.colorVariables = true
        return grammar
    }()

    static let rust: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("""
            fn let mut const static struct enum trait impl type pub crate mod self Self super use as dyn ref move \
            unsafe extern where async i8 i16 i32 i64 i128 u8 u16 u32 u64 u128 isize usize f32 f64 bool char str
            """)
        grammar.control = words("if else match for while loop break continue return in await")
        grammar.constants = words("true false")
        grammar.lineComments = [slashSlash]
        grammar.blockComment = cBlock
        grammar.quotes = [0x22]
        grammar.colorVariables = true
        return grammar
    }()

    static let javascript: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("""
            var let const function class extends new this super typeof instanceof delete void async static get set \
            of interface type enum implements declare readonly abstract public private protected namespace keyof \
            as is string number boolean any unknown never object symbol bigint constructor
            """)
        grammar.control = words("""
            if else for while do switch case default break continue return throw try catch finally import export \
            from await yield in
            """)
        grammar.constants = words("true false null undefined NaN Infinity")
        grammar.lineComments = [slashSlash]
        grammar.blockComment = cBlock
        grammar.quotes = [0x22, 0x27, 0x60]
        grammar.multilineQuotes = [0x60]
        grammar.colorVariables = true
        grammar.regexLiterals = true
        grammar.dollarVariables = false
        return grammar
    }()

    static let json: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.constants = words("true false null")
        grammar.lineComments = [slashSlash]
        grammar.blockComment = cBlock
        grammar.quotes = [0x22]
        grammar.quotedKeys = true
        grammar.capitalizedTypes = false
        return grammar
    }()

    static let python: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("def class lambda global nonlocal and or not is async self cls")
        grammar.control = words("""
            if elif else for while break continue return pass try except finally raise import from with as yield \
            await assert del match case in
            """)
        grammar.constants = words("True False None")
        grammar.lineComments = [hash]
        grammar.tripleQuotes = true
        return grammar
    }()

    static let ruby: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("def class module end self attr_accessor attr_reader attr_writer private public protected lambda proc")
        grammar.control = words("""
            if elsif else unless while until for in case when return break next redo yield begin rescue ensure \
            raise require require_relative include extend then do and or not
            """)
        grammar.constants = words("true false nil")
        grammar.lineComments = [hash]
        return grammar
    }()

    static let php: SyntaxGrammar = {
        var grammar = java
        grammar.keywords.formUnion(words("function echo print fn use namespace array"))
        grammar.lineComments = [slashSlash, hash]
        grammar.dollarVariables = true
        return grammar
    }()

    static func shell(_ language: String) -> SyntaxGrammar {
        var grammar = SyntaxGrammar()
        grammar.control = words("if then else elif fi for while until do done case esac in function return exit break continue")
        grammar.keywords = words("local export readonly declare unset alias source")
        if language == "dockerfile" {
            grammar.keywords = words("""
                FROM RUN CMD LABEL EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL \
                HEALTHCHECK SHELL AS
                """)
        }
        grammar.lineComments = [hash]
        grammar.dollarVariables = true
        grammar.capitalizedTypes = false
        grammar.lineKeys = language == "makefile"
        return grammar
    }

    static let sql: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("""
            select from where insert into values update set delete create table drop alter index join left right \
            inner outer on group by order having limit offset as and or not is in like between distinct union all \
            primary key foreign references default unique check view begin commit rollback case when then else end \
            exists int integer varchar text boolean date timestamp serial bigint real numeric with returning asc desc
            """)
        grammar.constants = words("null true false")
        grammar.lineComments = [Array("--".utf16)]
        grammar.blockComment = cBlock
        grammar.caseInsensitive = true
        grammar.capitalizedTypes = false
        return grammar
    }()

    static let lua: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.keywords = words("local function self")
        grammar.control = words("if then else elseif for while do repeat until return break in and or not goto end")
        grammar.constants = words("true false nil")
        grammar.lineComments = [Array("--".utf16)]
        return grammar
    }()

    static let config: SyntaxGrammar = {
        var grammar = SyntaxGrammar()
        grammar.constants = words("true false null yes no on off ~")
        grammar.lineComments = [hash]
        grammar.lineKeys = true
        grammar.capitalizedTypes = false
        return grammar
    }()

    static let css: SyntaxGrammar = {
        var grammar = SyntaxGrammar(kind: .css)
        grammar.lineComments = [slashSlash] // scss / less; harmless for css
        grammar.blockComment = cBlock
        return grammar
    }()
}
