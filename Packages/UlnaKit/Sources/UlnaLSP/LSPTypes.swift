import Foundation
import UlnaCore

// Lenient LSP types: each parses from `JSONValue` and tolerates missing or unexpected fields.

public extension TextPosition {
    init?(json: JSONValue?) {
        guard let json, let line = json["line"]?.int, let character = json["character"]?.int else { return nil }
        self.init(line: line, character: character)
    }
    var json: JSONValue { ["line": .int(line), "character": .int(character)] }
}

public extension TextSpan {
    init?(json: JSONValue?) {
        guard let start = TextPosition(json: json?["start"]), let end = TextPosition(json: json?["end"]) else { return nil }
        self.init(start: start, end: end)
    }
    var json: JSONValue { ["start": start.json, "end": end.json] }
}

public struct TextEdit: Sendable, Hashable {
    public var range: TextSpan
    public var newText: String

    public init(range: TextSpan, newText: String) {
        self.range = range
        self.newText = newText
    }

    public init?(json: JSONValue?) {
        guard let json, let newText = json["newText"]?.string else { return nil }
        // InsertReplaceEdit: use `insert`, matching VS Code's default `editor.suggest.insertMode`.
        guard let range = TextSpan(json: json["range"]) ?? TextSpan(json: json["insert"]) else { return nil }
        self.init(range: range, newText: newText)
    }
}

public struct Location: Sendable, Hashable {
    public var uri: URL
    public var range: TextSpan

    public init?(json: JSONValue?) {
        guard let json else { return nil }
        // Location or LocationLink.
        let uriString = json["uri"]?.string ?? json["targetUri"]?.string
        guard let uriString, let uri = URL(string: uriString),
              let range = TextSpan(json: json["range"]) ?? TextSpan(json: json["targetSelectionRange"])
                ?? TextSpan(json: json["targetRange"]) else { return nil }
        self.uri = uri
        self.range = range
    }

    /// `Location | Location[] | LocationLink[] | null`.
    public static func list(from json: JSONValue) -> [Location] {
        if let array = json.array { return array.compactMap { Location(json: $0) } }
        return Location(json: json).map { [$0] } ?? []
    }
}

/// Flattens `string | MarkupContent | MarkedString | MarkedString[]` to Markdown.
public enum Markup {
    public static func markdown(from json: JSONValue?) -> String? {
        guard let json else { return nil }
        switch json {
        case .string(let text): return text.isEmpty ? nil : text
        case .array(let items):
            let parts = items.compactMap { markdown(from: $0) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n---\n\n")
        case .object:
            if let value = json["value"]?.string {
                if let language = json["language"]?.string { return "```\(language)\n\(value)\n```" }
                return value.isEmpty ? nil : value
            }
            return nil
        default: return nil
        }
    }
}

public enum CompletionItemKind: Int, Sendable {
    case text = 1, method, function, constructor, field, variable, `class`, interface, module, property, unit, value,
         `enum`, keyword, snippet, color, file, reference, folder, enumMember, constant, `struct`, event, `operator`,
         typeParameter
}

public struct CompletionItem: Sendable, Hashable, Identifiable {
    public let id: Int
    public var label: String
    /// The label as shown: clangd prefixes " " or "•" (include-insertion marker), which isn't part of the name.
    public var displayLabel: String { label.trimmingCharacters(in: CharacterSet(charactersIn: " •")) }
    public var kind: CompletionItemKind?
    public var detail: String?
    public var documentation: String?
    public var sortText: String
    public var filterText: String
    public var insertText: String
    public var isSnippet: Bool
    public var textEdit: TextEdit?
    public var additionalTextEdits: [TextEdit]
    public var commitCharacters: [String]
    public var preselect: Bool
    /// The raw item, sent back for `completionItem/resolve`.
    public var raw: JSONValue

    public init?(json: JSONValue, index: Int, defaultCommitCharacters: [String] = []) {
        // `label` is required; LSP 3.17 `labelDetails` adds detail text.
        guard let label = json["label"]?.string else { return nil }
        self.id = index
        self.label = label
        self.kind = json["kind"]?.int.flatMap(CompletionItemKind.init(rawValue:))
        var detail = json["detail"]?.string
        if let labelDetail = json["labelDetails"]?["detail"]?.string, detail == nil { detail = labelDetail }
        self.detail = detail
        self.documentation = Markup.markdown(from: json["documentation"])
        self.sortText = json["sortText"]?.string ?? label
        self.filterText = json["filterText"]?.string
            ?? label.trimmingCharacters(in: CharacterSet(charactersIn: " •"))
        self.textEdit = TextEdit(json: json["textEdit"])
        self.insertText = textEdit?.newText ?? json["insertText"]?.string ?? label
        self.isSnippet = json["insertTextFormat"]?.int == 2
        self.additionalTextEdits = json["additionalTextEdits"]?.array?.compactMap { TextEdit(json: $0) } ?? []
        self.commitCharacters = json["commitCharacters"]?.array?.compactMap(\.string) ?? defaultCommitCharacters
        self.preselect = json["preselect"]?.bool ?? false
        self.raw = json
    }

    /// `CompletionItem[] | CompletionList | null`.
    public static func list(from json: JSONValue) -> (items: [CompletionItem], isIncomplete: Bool) {
        let defaults = json["itemDefaults"]?["commitCharacters"]?.array?.compactMap(\.string) ?? []
        let rawItems = json.array ?? json["items"]?.array ?? []
        let items = rawItems.enumerated().compactMap { index, item in
            CompletionItem(json: item, index: index, defaultCommitCharacters: defaults)
        }
        return (items, json["isIncomplete"]?.bool ?? false)
    }
}

public enum DiagnosticSeverity: Int, Sendable, Comparable {
    case error = 1, warning, information, hint
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct Diagnostic: Sendable, Hashable {
    public var range: TextSpan
    public var severity: DiagnosticSeverity
    public var message: String
    public var source: String?
    public var code: String?

    public init(range: TextSpan, severity: DiagnosticSeverity, message: String, source: String? = nil, code: String? = nil) {
        self.range = range
        self.severity = severity
        self.message = message
        self.source = source
        self.code = code
    }

    public init?(json: JSONValue) {
        guard let range = TextSpan(json: json["range"]), let message = json["message"]?.string else { return nil }
        self.range = range
        self.severity = json["severity"]?.int.flatMap(DiagnosticSeverity.init(rawValue:)) ?? .error
        self.message = message
        self.source = json["source"]?.string
        self.code = json["code"]?.string ?? json["code"]?.int.map(String.init)
    }
}
