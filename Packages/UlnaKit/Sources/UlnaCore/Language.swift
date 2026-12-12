import Foundation

/// A VS Code language identifier (`typescript`, `swift`, `plaintext`, ...).
public struct LanguageID: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let plaintext = LanguageID("plaintext")

    /// Detects the language from a file name, using the same identifiers as VS Code.
    public static func detect(for url: URL) -> LanguageID {
        let name = url.lastPathComponent.lowercased()
        if let byName = byFileName[name] { return byName }
        let ext = url.pathExtension.lowercased()
        return byExtension[ext] ?? .plaintext
    }

    /// Human readable name for the status bar.
    public var displayName: String { Self.displayNames[rawValue] ?? rawValue.capitalized }

    private static let byFileName: [String: LanguageID] = [
        "dockerfile": LanguageID("dockerfile"),
        "makefile": LanguageID("makefile"),
        "package.json": LanguageID("json"),
        "tsconfig.json": LanguageID("jsonc"),
        "jsconfig.json": LanguageID("jsonc"),
        ".gitignore": LanguageID("ignore"),
        "podfile": LanguageID("ruby"),
        "gemfile": LanguageID("ruby"),
    ]

    private static let byExtension: [String: LanguageID] = {
        let table: [String: [String]] = [
            "swift": ["swift"],
            "typescript": ["ts", "mts", "cts"],
            "typescriptreact": ["tsx"],
            "javascript": ["js", "mjs", "cjs"],
            "javascriptreact": ["jsx"],
            "json": ["json"],
            "jsonc": ["jsonc"],
            "python": ["py", "pyi"],
            "markdown": ["md", "markdown"],
            "c": ["c", "h"],
            "cpp": ["cc", "cpp", "cxx", "hpp", "hh", "hxx"],
            "objective-c": ["m"],
            "objective-cpp": ["mm"],
            "go": ["go"],
            "rust": ["rs"],
            "java": ["java"],
            "kotlin": ["kt", "kts"],
            "ruby": ["rb"],
            "php": ["php"],
            "html": ["html", "htm"],
            "css": ["css"],
            "scss": ["scss"],
            "less": ["less"],
            "yaml": ["yml", "yaml"],
            "toml": ["toml"],
            "xml": ["xml", "plist", "xib", "storyboard"],
            "svg": ["svg"],
            "shellscript": ["sh", "bash", "zsh"],
            "sql": ["sql"],
            "lua": ["lua"],
            "dart": ["dart"],
            "csharp": ["cs"],
        ]
        var result: [String: LanguageID] = [:]
        for (language, extensions) in table {
            for ext in extensions { result[ext] = LanguageID(language) }
        }
        return result
    }()

    private static let displayNames: [String: String] = [
        "plaintext": "Plain Text", "typescript": "TypeScript", "typescriptreact": "TypeScript JSX",
        "javascript": "JavaScript", "javascriptreact": "JavaScript JSX", "json": "JSON",
        "jsonc": "JSON with Comments", "python": "Python", "markdown": "Markdown", "c": "C",
        "cpp": "C++", "objective-c": "Objective-C", "objective-cpp": "Objective-C++", "go": "Go",
        "rust": "Rust", "html": "HTML", "css": "CSS", "scss": "SCSS", "yaml": "YAML", "toml": "TOML",
        "xml": "XML", "svg": "SVG", "shellscript": "Shell Script", "sql": "SQL", "csharp": "C#", "php": "PHP",
    ]
}
