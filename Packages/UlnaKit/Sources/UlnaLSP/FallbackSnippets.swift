import Foundation
import UlnaCore

/// Built-in snippets offered when no language server answers (`for`, `if`, `def`…), in VS Code snippet syntax.
public struct SnippetTemplate: Sendable {
    public var label: String
    public var detail: String
    public var body: String
}

public enum FallbackSnippets {
    public static func templates(for language: LanguageID) -> [SnippetTemplate] {
        func t(_ label: String, _ detail: String, _ body: String) -> SnippetTemplate {
            SnippetTemplate(label: label, detail: detail, body: body)
        }
        switch language.rawValue {
        case "python":
            return [
                t("for", "for loop", "for ${1:item} in ${2:items}:\n\t$0"),
                t("fori", "for i in range", "for ${1:i} in range(${2:n}):\n\t$0"),
                t("while", "while loop", "while ${1:condition}:\n\t$0"),
                t("if", "if statement", "if ${1:condition}:\n\t$0"),
                t("ifelse", "if / else", "if ${1:condition}:\n\t$2\nelse:\n\t$0"),
                t("elif", "elif branch", "elif ${1:condition}:\n\t$0"),
                t("def", "function", "def ${1:name}(${2:args}):\n\t${0:pass}"),
                t("class", "class", "class ${1:Name}:\n\tdef __init__(self${2:, args}):\n\t\t${0:pass}"),
                t("try", "try / except", "try:\n\t$1\nexcept ${2:Exception} as ${3:e}:\n\t$0"),
                t("with", "with statement", "with ${1:expr} as ${2:name}:\n\t$0"),
                t("main", "if __name__ == main", "if __name__ == \"__main__\":\n\t$0"),
            ]
        case "javascript", "javascriptreact", "typescript", "typescriptreact":
            return [
                t("for", "for loop", "for (let ${1:i} = 0; $1 < ${2:length}; $1++) {\n\t$0\n}"),
                t("forof", "for…of loop", "for (const ${1:item} of ${2:items}) {\n\t$0\n}"),
                t("forin", "for…in loop", "for (const ${1:key} in ${2:object}) {\n\t$0\n}"),
                t("while", "while loop", "while (${1:condition}) {\n\t$0\n}"),
                t("if", "if statement", "if (${1:condition}) {\n\t$0\n}"),
                t("ifelse", "if / else", "if (${1:condition}) {\n\t$2\n} else {\n\t$0\n}"),
                t("function", "function", "function ${1:name}(${2:args}) {\n\t$0\n}"),
                t("class", "class", "class ${1:Name} {\n\tconstructor(${2:args}) {\n\t\t$0\n\t}\n}"),
                t("try", "try / catch", "try {\n\t$1\n} catch (${2:error}) {\n\t$0\n}"),
                t("log", "console.log", "console.log($0)"),
            ]
        case "c", "cpp", "objective-c", "objective-cpp", "java", "csharp", "kotlin", "dart":
            return [
                t("for", "for loop", "for (int ${1:i} = 0; $1 < ${2:n}; $1++) {\n\t$0\n}"),
                t("while", "while loop", "while (${1:condition}) {\n\t$0\n}"),
                t("if", "if statement", "if (${1:condition}) {\n\t$0\n}"),
                t("ifelse", "if / else", "if (${1:condition}) {\n\t$2\n} else {\n\t$0\n}"),
                t("switch", "switch", "switch (${1:value}) {\ncase ${2:x}:\n\t$0\n\tbreak;\ndefault:\n\tbreak;\n}"),
            ]
        case "swift":
            return [
                t("for", "for loop", "for ${1:item} in ${2:items} {\n\t$0\n}"),
                t("while", "while loop", "while ${1:condition} {\n\t$0\n}"),
                t("if", "if statement", "if ${1:condition} {\n\t$0\n}"),
                t("guard", "guard", "guard ${1:condition} else {\n\t${0:return}\n}"),
                t("func", "function", "func ${1:name}(${2:args}) {\n\t$0\n}"),
            ]
        case "go":
            return [
                t("for", "for loop", "for ${1:i} := 0; $1 < ${2:n}; $1++ {\n\t$0\n}"),
                t("forr", "for range", "for ${1:_, v} := range ${2:items} {\n\t$0\n}"),
                t("if", "if statement", "if ${1:condition} {\n\t$0\n}"),
                t("iferr", "if err != nil", "if err != nil {\n\t${0:return err}\n}"),
                t("func", "function", "func ${1:name}(${2:args}) ${3:error} {\n\t$0\n}"),
            ]
        case "rust":
            return [
                t("for", "for loop", "for ${1:item} in ${2:items} {\n\t$0\n}"),
                t("while", "while loop", "while ${1:condition} {\n\t$0\n}"),
                t("if", "if statement", "if ${1:condition} {\n\t$0\n}"),
                t("fn", "function", "fn ${1:name}(${2:args}) {\n\t$0\n}"),
                t("match", "match", "match ${1:value} {\n\t${2:pattern} => $0,\n\t_ => {}\n}"),
            ]
        case "ruby":
            return [
                t("for", "each loop", "${1:items}.each do |${2:item}|\n\t$0\nend"),
                t("if", "if statement", "if ${1:condition}\n\t$0\nend"),
                t("def", "method", "def ${1:name}(${2:args})\n\t$0\nend"),
            ]
        case "shellscript":
            return [
                t("for", "for loop", "for ${1:item} in ${2:items}; do\n\t$0\ndone"),
                t("while", "while loop", "while ${1:condition}; do\n\t$0\ndone"),
                t("if", "if statement", "if ${1:condition}; then\n\t$0\nfi"),
            ]
        default:
            return []
        }
    }
}
