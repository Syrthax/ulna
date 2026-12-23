import Foundation
import UlnaCore

// Result types for the navigation, refactoring and formatting requests. Like `LSPTypes`, each parses leniently:
// a missing or oddly shaped field drops that entry instead of failing the whole response.

public extension Diagnostic {
    /// The wire shape, sent back to the server with code-action requests.
    var json: JSONValue {
        var value: JSONValue = ["range": range.json, "severity": .int(severity.rawValue), "message": .string(message)]
        if case .object(var object) = value {
            if let source { object["source"] = .string(source) }
            if let code { object["code"] = Int(code).map(JSONValue.int) ?? .string(code) }
            value = .object(object)
        }
        return value
    }
}

/// Edits grouped by file. Resource operations (create, rename, delete) are counted but not carried out.
public struct WorkspaceEdit: Sendable, Hashable {
    public var changes: [URL: [TextEdit]]
    /// Files in the order the server listed them, so applying them is predictable.
    public var order: [URL]
    public var skippedOperations: Int

    public var isEmpty: Bool { changes.values.allSatisfy(\.isEmpty) }
    public var editCount: Int { changes.values.reduce(0) { $0 + $1.count } }

    public init(changes: [URL: [TextEdit]] = [:], order: [URL] = [], skippedOperations: Int = 0) {
        self.changes = changes
        self.order = order.isEmpty ? Array(changes.keys) : order
        self.skippedOperations = skippedOperations
    }

    public init?(json: JSONValue?) {
        guard let json, !json.isNull else { return nil }
        var changes: [URL: [TextEdit]] = [:]
        var order: [URL] = []
        var skipped = 0
        func add(_ url: URL, _ edits: [TextEdit]) {
            let key = url.standardizedFileURL
            if changes[key] == nil { order.append(key) }
            changes[key, default: []] += edits
        }
        if let documentChanges = json["documentChanges"]?.array {
            for change in documentChanges {
                if let uriString = change["textDocument"]?["uri"]?.string, let url = URL(string: uriString) {
                    add(url, change["edits"]?.array?.compactMap { TextEdit(json: $0) } ?? [])
                } else if change["kind"]?.string != nil {
                    skipped += 1
                }
            }
        } else if let object = json["changes"]?.object {
            for (uriString, edits) in object.sorted(by: { $0.key < $1.key }) {
                guard let url = URL(string: uriString) else { continue }
                add(url, edits.array?.compactMap { TextEdit(json: $0) } ?? [])
            }
        }
        self.init(changes: changes, order: order, skippedOperations: skipped)
    }
}

// MARK: - Signature help

public struct SignatureInformation: Sendable, Hashable {
    public var label: String
    public var documentation: String?
    /// Each parameter's range inside `label`, in UTF-16 units (nil when the server gave none we can locate).
    public var parameters: [NSRange?]
    public var parameterDocumentation: [String?]
    public var activeParameter: Int?
}

public struct SignatureHelp: Sendable, Hashable {
    public var signatures: [SignatureInformation]
    public var activeSignature: Int
    public var activeParameter: Int

    public var active: SignatureInformation? {
        guard !signatures.isEmpty else { return nil }
        return signatures[min(max(activeSignature, 0), signatures.count - 1)]
    }

    /// The highlighted parameter's range in the active label, if known.
    public var activeParameterRange: NSRange? {
        guard let signature = active else { return nil }
        let index = signature.activeParameter ?? activeParameter
        guard signature.parameters.indices.contains(index) else { return nil }
        return signature.parameters[index]
    }

    public init(signatures: [SignatureInformation], activeSignature: Int, activeParameter: Int) {
        self.signatures = signatures
        self.activeSignature = activeSignature
        self.activeParameter = activeParameter
    }

    public init?(json: JSONValue?) {
        guard let json, let raw = json["signatures"]?.array, !raw.isEmpty else { return nil }
        let signatures: [SignatureInformation] = raw.compactMap { item in
            guard let label = item["label"]?.string else { return nil }
            let parameters = item["parameters"]?.array ?? []
            var ranges: [NSRange?] = []
            var docs: [String?] = []
            var searchFrom = label.startIndex
            for parameter in parameters {
                docs.append(Markup.markdown(from: parameter["documentation"]))
                let labelValue = parameter["label"]
                if let pair = labelValue?.array, pair.count == 2, let start = pair[0].int, let end = pair[1].int,
                   start >= 0, end >= start, end <= label.utf16.count {
                    ranges.append(NSRange(location: start, length: end - start))
                } else if let text = labelValue?.string, !text.isEmpty,
                          let found = label.range(of: text, range: searchFrom..<label.endIndex) {
                    ranges.append(NSRange(found, in: label))
                    searchFrom = found.upperBound
                } else {
                    ranges.append(nil)
                }
            }
            return SignatureInformation(
                label: label, documentation: Markup.markdown(from: item["documentation"]),
                parameters: ranges, parameterDocumentation: docs, activeParameter: item["activeParameter"]?.int
            )
        }
        guard !signatures.isEmpty else { return nil }
        self.init(
            signatures: signatures, activeSignature: json["activeSignature"]?.int ?? 0,
            activeParameter: json["activeParameter"]?.int ?? 0
        )
    }
}

// MARK: - Code actions

public struct CodeAction: Sendable, Hashable, Identifiable {
    public let id: Int
    public var title: String
    public var kind: String?
    public var isPreferred: Bool
    public var disabledReason: String?
    public var edit: WorkspaceEdit?
    public var command: ServerCommand?
    /// The raw item, sent back for `codeAction/resolve`.
    public var raw: JSONValue

    public struct ServerCommand: Sendable, Hashable {
        public var command: String
        public var arguments: [JSONValue]
    }

    public var isQuickFix: Bool { kind?.hasPrefix("quickfix") == true }

    public init?(json: JSONValue, index: Int) {
        guard let title = json["title"]?.string else { return nil }
        id = index
        self.title = title
        kind = json["kind"]?.string
        isPreferred = json["isPreferred"]?.bool ?? false
        disabledReason = json["disabled"]?["reason"]?.string
        edit = WorkspaceEdit(json: json["edit"])
        // Either a CodeAction with an optional nested `command`, or a bare Command (`command` is the id).
        let commandJSON = json["command"]
        if let nested = commandJSON?["command"]?.string {
            command = ServerCommand(command: nested, arguments: commandJSON?["arguments"]?.array ?? [])
        } else if let bare = commandJSON?.string {
            command = ServerCommand(command: bare, arguments: json["arguments"]?.array ?? [])
        }
        raw = json
    }

    public static func list(from json: JSONValue) -> [CodeAction] {
        (json.array ?? []).enumerated().compactMap { CodeAction(json: $1, index: $0) }
    }
}

// MARK: - Symbols

public enum SymbolKind: Int, Sendable {
    case file = 1, module, namespace, package, `class`, method, property, field, constructor, `enum`, interface,
         function, variable, constant, string, number, boolean, array, object, key, null, enumMember, `struct`,
         event, `operator`, typeParameter

    /// An SF Symbol for the palette.
    public var symbolName: String {
        switch self {
        case .file: "doc"
        case .module, .namespace, .package: "shippingbox"
        case .class, .struct, .object: "cube"
        case .method, .function, .constructor: "function"
        case .property, .field, .key: "rectangle.and.pencil.and.ellipsis"
        case .enum, .enumMember: "list.bullet"
        case .interface: "square.on.square"
        case .variable, .constant: "x.squareroot"
        case .string: "textformat"
        case .number: "number"
        case .boolean: "checkmark.circle"
        case .array: "square.grid.3x3"
        case .event: "bolt"
        case .operator: "plus.forwardslash.minus"
        case .typeParameter: "t.square"
        case .null: "circle.slash"
        }
    }
}

public struct SymbolItem: Sendable, Hashable, Identifiable {
    public let id: Int
    public var name: String
    public var detail: String?
    public var kind: SymbolKind
    /// Where to jump to (the name for hierarchical symbols).
    public var uri: URL?
    public var position: TextPosition
    /// Enclosing symbol or container, for display.
    public var container: String?
    public var depth: Int
    /// The whole symbol, body included (hierarchical symbols only), for "where is the caret".
    public var range: TextSpan?

    public init(id: Int, name: String, detail: String?, kind: SymbolKind, uri: URL?, position: TextPosition,
                container: String?, depth: Int, range: TextSpan? = nil) {
        self.range = range
        self.id = id
        self.name = name
        self.detail = detail
        self.kind = kind
        self.uri = uri
        self.position = position
        self.container = container
        self.depth = depth
    }
}

public enum SymbolParser {
    /// `DocumentSymbol[] | SymbolInformation[]`, flattened in document order.
    public static func documentSymbols(from json: JSONValue, in url: URL) -> [SymbolItem] {
        var items: [SymbolItem] = []
        func walk(_ array: [JSONValue], container: String?, depth: Int) {
            for entry in array {
                guard let name = entry["name"]?.string else { continue }
                let kind = entry["kind"]?.int.flatMap(SymbolKind.init(rawValue:)) ?? .variable
                if let selection = TextSpan(json: entry["selectionRange"]) ?? TextSpan(json: entry["range"]) {
                    items.append(SymbolItem(
                        id: items.count, name: name, detail: entry["detail"]?.string, kind: kind, uri: url,
                        position: selection.start, container: container, depth: depth,
                        range: TextSpan(json: entry["range"]) ?? selection
                    ))
                    if let children = entry["children"]?.array { walk(children, container: name, depth: depth + 1) }
                } else if let location = Location(json: entry["location"]) {
                    items.append(SymbolItem(
                        id: items.count, name: name, detail: nil, kind: kind, uri: location.uri,
                        position: location.range.start, container: entry["containerName"]?.string, depth: depth,
                        range: location.range
                    ))
                }
            }
        }
        walk(json.array ?? [], container: nil, depth: 0)
        return items
    }

    /// The chain of symbols enclosing `position` (outermost first), from a flattened `documentSymbols` list.
    /// Flat `SymbolInformation` lists are nested by range containment.
    public static func path(in symbols: [SymbolItem], at position: TextPosition) -> [SymbolItem] {
        let containing = symbols.filter { symbol in
            guard let range = symbol.range else { return false }
            return range.start <= position && position <= range.end
        }
        // Outermost first: wider ranges, then deeper items, win ties in document order.
        return containing.sorted { lhs, rhs in
            guard let left = lhs.range, let right = rhs.range else { return lhs.id < rhs.id }
            if left.start != right.start { return left.start < right.start }
            if left.end != right.end { return left.end > right.end }
            return lhs.depth < rhs.depth
        }
    }

    /// Sticky scroll: the multi-line symbols that started above `topLine` and are still open there, outermost first,
    /// at most `limit` (the innermost ones are kept). One row per start line.
    public static func sticky(in symbols: [SymbolItem], topLine: Int, limit: Int = 3) -> [SymbolItem] {
        var rows: [SymbolItem] = []
        for symbol in path(in: symbols, at: TextPosition(line: topLine, character: 0)) {
            guard let range = symbol.range, range.start.line < topLine, range.end.line > range.start.line else { continue }
            if let last = rows.last, last.range?.start.line == range.start.line { rows.removeLast() }
            rows.append(symbol)
        }
        return Array(rows.suffix(limit))
    }

    /// `SymbolInformation[] | WorkspaceSymbol[]`.
    public static func workspaceSymbols(from json: JSONValue) -> [SymbolItem] {
        (json.array ?? []).enumerated().compactMap { index, entry in
            guard let name = entry["name"]?.string,
                  let uriString = entry["location"]?["uri"]?.string, let uri = URL(string: uriString) else { return nil }
            // A WorkspaceSymbol may omit the range; jump to the top of the file then.
            let position = TextSpan(json: entry["location"]?["range"])?.start ?? TextPosition(line: 0, character: 0)
            return SymbolItem(
                id: index, name: name, detail: nil, kind: entry["kind"]?.int.flatMap(SymbolKind.init(rawValue:)) ?? .variable,
                uri: uri, position: position, container: entry["containerName"]?.string, depth: 0
            )
        }
    }
}

// MARK: - Rename

public struct RenameTarget: Sendable, Hashable {
    public var range: TextSpan?
    public var placeholder: String?

    /// `Range | { range, placeholder } | { defaultBehavior: true }`. Nil means the server refused (nothing to rename).
    public init?(json: JSONValue?) {
        guard let json, !json.isNull else { return nil }
        if json["defaultBehavior"]?.bool == true {
            range = nil
            placeholder = nil
        } else if let span = TextSpan(json: json) {
            range = span
            placeholder = nil
        } else if let span = TextSpan(json: json["range"]) {
            range = span
            placeholder = json["placeholder"]?.string
        } else {
            return nil
        }
    }
}

// MARK: - Inlay hints

/// A label drawn inside the code: a parameter name before an argument, an inferred type after a name.
public struct InlayHint: Sendable, Hashable {
    public enum Kind: Int, Sendable { case type = 1, parameter = 2 }
    public var position: TextPosition
    public var label: String
    public var kind: Kind?
    public var paddingLeft: Bool
    public var paddingRight: Bool

    public init(position: TextPosition, label: String, kind: Kind?, paddingLeft: Bool, paddingRight: Bool) {
        self.position = position
        self.label = label
        self.kind = kind
        self.paddingLeft = paddingLeft
        self.paddingRight = paddingRight
    }

    /// `InlayHint[]`; labels may be a string or parts. Empty and absurdly long labels are dropped.
    public static func parse(_ json: JSONValue) -> [InlayHint] {
        (json.array ?? []).prefix(5000).compactMap { entry in
            guard let position = TextPosition(json: entry["position"]) else { return nil }
            let label: String
            if let text = entry["label"]?.string {
                label = text
            } else {
                label = (entry["label"]?.array ?? []).compactMap { $0["value"]?.string }.joined()
            }
            let trimmed = label.trimmingCharacters(in: .newlines)
            guard !trimmed.isEmpty, trimmed.count <= 80 else { return nil }
            return InlayHint(
                position: position, label: trimmed, kind: entry["kind"]?.int.flatMap(Kind.init(rawValue:)),
                paddingLeft: entry["paddingLeft"]?.bool ?? false, paddingRight: entry["paddingRight"]?.bool ?? false
            )
        }
    }
}
