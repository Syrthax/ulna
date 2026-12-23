import Foundation
import UlnaCore
import UlnaLSP

/// A colour from an extension: CSS hex (`#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`), `rgb()`/`rgba()`, or a common name.
public struct RGBA: Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init?(css text: String?) {
        guard let raw = text?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return nil }
        if raw.hasPrefix("#") {
            let hex = Array(raw.dropFirst())
            guard hex.allSatisfy(\.isHexDigit) else { return nil }
            func value(_ digits: ArraySlice<Character>) -> Double {
                let text = digits.count == 1 ? String(digits) + String(digits) : String(digits)
                return Double(UInt8(text, radix: 16) ?? 0) / 255
            }
            switch hex.count {
            case 3, 4:
                self.init(red: value(hex[0...0]), green: value(hex[1...1]), blue: value(hex[2...2]), alpha: hex.count == 4 ? value(hex[3...3]) : 1)
            case 6, 8:
                self.init(red: value(hex[0...1]), green: value(hex[2...3]), blue: value(hex[4...5]), alpha: hex.count == 8 ? value(hex[6...7]) : 1)
            default:
                return nil
            }
            return
        }
        if raw.hasPrefix("rgb"), let open = raw.firstIndex(of: "("), let close = raw.lastIndex(of: ")"), open < close {
            let parts = raw[raw.index(after: open)..<close]
                .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count >= 3 else { return nil }
            func channel(_ text: String) -> Double? {
                if text.hasSuffix("%") { return Double(text.dropLast()).map { $0 / 100 } }
                return Double(text).map { $0 / 255 }
            }
            func alpha(_ text: String) -> Double? {
                if text.hasSuffix("%") { return Double(text.dropLast()).map { $0 / 100 } }
                return Double(text)
            }
            guard let red = channel(parts[0]), let green = channel(parts[1]), let blue = channel(parts[2]) else { return nil }
            self.init(red: red, green: green, blue: blue, alpha: parts.count > 3 ? (alpha(parts[3]) ?? 1) : 1)
            return
        }
        guard let named = Self.names[raw] else { return nil }
        self = named
    }

    private static let names: [String: RGBA] = [
        "transparent": RGBA(red: 0, green: 0, blue: 0, alpha: 0),
        "black": RGBA(red: 0, green: 0, blue: 0), "white": RGBA(red: 1, green: 1, blue: 1),
        "red": RGBA(red: 1, green: 0, blue: 0), "green": RGBA(red: 0, green: 0.5, blue: 0), "lime": RGBA(red: 0, green: 1, blue: 0),
        "blue": RGBA(red: 0, green: 0, blue: 1), "yellow": RGBA(red: 1, green: 1, blue: 0), "orange": RGBA(red: 1, green: 0.65, blue: 0),
        "purple": RGBA(red: 0.5, green: 0, blue: 0.5), "gray": RGBA(red: 0.5, green: 0.5, blue: 0.5), "grey": RGBA(red: 0.5, green: 0.5, blue: 0.5),
        "cyan": RGBA(red: 0, green: 1, blue: 1), "magenta": RGBA(red: 1, green: 0, blue: 1), "pink": RGBA(red: 1, green: 0.75, blue: 0.8),
    ]
}

/// A CSS length the way decorations use it (`3ch`, `20px`, `1em`).
public enum CSSLength: Equatable, Hashable, Sendable {
    case points(Double)
    case characters(Double)
    case ems(Double)

    public init?(_ text: some StringProtocol) {
        let raw = text.trimmingCharacters(in: .whitespaces).lowercased()
        func number(_ suffix: String) -> Double? { raw.hasSuffix(suffix) ? Double(raw.dropLast(suffix.count)) : nil }
        if let value = number("px") { self = .points(value) } else if let value = number("ch") { self = .characters(value) } else if let value = number("em") ?? number("rem") {
            self = .ems(value)
        } else if let value = Double(raw) { self = .points(value) } else { return nil }
    }

    public func points(characterWidth: Double, fontSize: Double) -> Double {
        switch self {
        case .points(let value): value
        case .characters(let value): value * characterWidth
        case .ems(let value): value * fontSize
        }
    }

    /// The left side of a CSS `margin` shorthand (`0 0 0 3ch` → 3ch, `0 2ch` → 2ch, `1ch` → 1ch).
    public static func leftMargin(_ shorthand: String?) -> CSSLength? {
        let parts = (shorthand ?? "").split(separator: " ").compactMap { CSSLength($0) }
        switch parts.count {
        case 1: return parts[0]
        case 2, 3: return parts[1]
        case 4...: return parts[3]
        default: return nil
        }
    }
}

public enum DecorationLineStyle: String, Equatable, Hashable, Sendable {
    case solid, wavy, dotted, dashed
}

/// Text drawn before or after a decorated range (Error Lens' messages, GitLens' blame).
public struct DecorationAttachment: Equatable, Hashable, Sendable {
    public var contentText: String?
    public var color: RGBA?
    public var backgroundColor: RGBA?
    public var borderColor: RGBA?
    public var italic = false
    public var bold = false
    public var margin: CSSLength?

    public init(json: JSONValue?) {
        contentText = json?["contentText"]?.string
        color = RGBA(css: json?["color"]?.string)
        backgroundColor = RGBA(css: json?["backgroundColor"]?.string)
        let border = DecorationStyle.border(json?["border"]?.string)
        borderColor = RGBA(css: json?["borderColor"]?.string) ?? border.color
        italic = json?["fontStyle"]?.string?.lowercased() == "italic"
        bold = DecorationStyle.isBold(json?["fontWeight"]?.string)
        margin = CSSLength.leftMargin(json?["margin"]?.string)
    }

    /// An instance's render options over its type's: set fields win.
    public func overriding(_ base: DecorationAttachment?) -> DecorationAttachment {
        guard var merged = base else { return self }
        if let contentText { merged.contentText = contentText }
        if let color { merged.color = color }
        if let backgroundColor { merged.backgroundColor = backgroundColor }
        if let borderColor { merged.borderColor = borderColor }
        if italic { merged.italic = true }
        if bold { merged.bold = true }
        if let margin { merged.margin = margin }
        return merged
    }

    public var isEmpty: Bool { (contentText ?? "").isEmpty }
}

/// A `TextEditorDecorationType`'s look, with theme colours already resolved by the host.
public struct DecorationStyle: Equatable, Hashable, Sendable {
    public var backgroundColor: RGBA?
    public var color: RGBA?
    public var borderColor: RGBA?
    public var borderWidth: Double = 0
    public var borderStyle: DecorationLineStyle = .solid
    public var borderRadius: Double = 0
    public var underline: DecorationLineStyle?
    public var underlineColor: RGBA?
    public var strikethrough = false
    public var opacity: Double?
    public var bold = false
    public var italic = false
    public var isWholeLine = false
    public var before: DecorationAttachment?
    public var after: DecorationAttachment?

    public init() {}

    public init(json: JSONValue?) {
        backgroundColor = RGBA(css: json?["backgroundColor"]?.string)
        color = RGBA(css: json?["color"]?.string)
        let border = Self.border(json?["border"]?.string)
        let outline = Self.border(json?["outline"]?.string)
        borderColor = RGBA(css: json?["borderColor"]?.string) ?? border.color ?? RGBA(css: json?["outlineColor"]?.string) ?? outline.color
        borderWidth = json?["borderWidth"]?.string.flatMap { CSSLength($0)?.points(characterWidth: 7, fontSize: 13) } ?? border.width ?? outline.width ?? 0
        if let style = json?["borderStyle"]?.string.flatMap({ DecorationLineStyle(rawValue: $0.lowercased()) }) ?? border.style { borderStyle = style }
        if borderColor != nil, borderWidth == 0, json?["borderStyle"]?.string != nil || border.style != nil { borderWidth = 1 }
        borderRadius = json?["borderRadius"]?.string.flatMap { CSSLength($0)?.points(characterWidth: 7, fontSize: 13) } ?? 0
        let decoration = Self.textDecoration(json?["textDecoration"]?.string)
        underline = decoration.underline
        underlineColor = decoration.color
        strikethrough = decoration.strikethrough
        opacity = json?["opacity"]?.string.flatMap { Double($0) } ?? json?["opacity"]?.double ?? decoration.opacity
        bold = Self.isBold(json?["fontWeight"]?.string)
        italic = json?["fontStyle"]?.string?.lowercased() == "italic"
        isWholeLine = json?["isWholeLine"]?.bool ?? false
        before = json?["before"].flatMap { $0 == .null ? nil : DecorationAttachment(json: $0) }
        after = json?["after"].flatMap { $0 == .null ? nil : DecorationAttachment(json: $0) }
    }

    static func isBold(_ weight: String?) -> Bool {
        guard let weight = weight?.lowercased() else { return false }
        return weight == "bold" || weight == "bolder" || (Int(weight) ?? 0) >= 600
    }

    /// `1px solid red` → width, style, colour, in any order.
    static func border(_ text: String?) -> (width: Double?, style: DecorationLineStyle?, color: RGBA?) {
        var result: (width: Double?, style: DecorationLineStyle?, color: RGBA?) = (nil, nil, nil)
        for part in (text ?? "").split(separator: " ") where !part.isEmpty {
            if let style = DecorationLineStyle(rawValue: part.lowercased()) { result.style = style } else if let length = CSSLength(part) {
                result.width = length.points(characterWidth: 7, fontSize: 13)
            } else if let color = RGBA(css: String(part)) { result.color = color }
        }
        return result
    }

    /// `underline wavy red`, `line-through`, and the `none; opacity: 0.5` trick extensions use to inject CSS.
    static func textDecoration(_ text: String?) -> (underline: DecorationLineStyle?, color: RGBA?, strikethrough: Bool, opacity: Double?) {
        guard let text = text?.lowercased(), !text.isEmpty else { return (nil, nil, false, nil) }
        let declarations = text.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        var opacity: Double?
        for declaration in declarations.dropFirst() {
            let pair = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, pair[0] == "opacity" { opacity = Double(pair[1]) }
        }
        let words = (declarations.first ?? "").split(separator: " ").map(String.init)
        let underlined = words.contains("underline")
        let style = words.compactMap { DecorationLineStyle(rawValue: $0) }.first
        let color = words.lazy.compactMap { RGBA(css: $0) }.first
        return (underlined ? (style ?? .solid) : nil, color, words.contains("line-through"), opacity)
    }

    public var drawsSomething: Bool {
        backgroundColor != nil || color != nil || borderWidth > 0 || underline != nil || strikethrough || opacity != nil
            || !(before?.isEmpty ?? true) || !(after?.isEmpty ?? true)
    }
}

/// One decorated range, as `setDecorations` sent it.
public struct DecorationItem: Equatable, Hashable, Sendable {
    public var range: TextSpan
    public var before: DecorationAttachment?
    public var after: DecorationAttachment?
    public var hover: String?

    public init(range: TextSpan, before: DecorationAttachment? = nil, after: DecorationAttachment? = nil, hover: String? = nil) {
        self.range = range
        self.before = before
        self.after = after
        self.hover = hover
    }

    public init?(json: JSONValue) {
        guard let range = TextSpan(json: json["range"]) else { return nil }
        self.range = range
        before = json["before"].flatMap { $0 == .null ? nil : DecorationAttachment(json: $0) }
        after = json["after"].flatMap { $0 == .null ? nil : DecorationAttachment(json: $0) }
        hover = json["hover"]?.string
    }
}

/// What an editor draws: a range with its type's style and the instance's text merged in.
public struct ExtensionDecoration: Equatable, Hashable, Sendable {
    public var range: TextSpan
    public var style: DecorationStyle
    public var before: DecorationAttachment?
    public var after: DecorationAttachment?
    public var hover: String?

    public init(style: DecorationStyle, item: DecorationItem) {
        range = item.range
        self.style = style
        before = item.before.map { $0.overriding(style.before) } ?? style.before
        after = item.after.map { $0.overriding(style.after) } ?? style.after
        hover = item.hover
    }
}

/// An extension's quick fix or refactoring, run by id (its edit and arguments stay in the host).
public struct HostCodeAction: Equatable, Sendable {
    public let id: Int
    public let title: String
    public let kind: String?
    public let isPreferred: Bool

    public init?(json: JSONValue) {
        guard let id = json["id"]?.int, let title = json["title"]?.string, !title.isEmpty else { return nil }
        self.id = id
        self.title = title
        kind = json["kind"]?.string
        isPreferred = json["isPreferred"]?.bool ?? false
    }
}

/// "3 references" above a line, run by id.
public struct HostCodeLens: Equatable, Hashable, Sendable {
    public let id: Int
    public let line: Int
    public let title: String

    public init(id: Int, line: Int, title: String) {
        self.id = id
        self.line = line
        self.title = title
    }

    public init?(json: JSONValue) {
        guard let id = json["id"]?.int, let line = json["line"]?.int, line >= 0, let title = json["title"]?.string, !title.isEmpty else { return nil }
        self.init(id: id, line: line, title: title)
    }
}

public extension DecorationItem {
    /// Moves the range with an edit that removed and added line breaks at `editLine` (as VS Code tracks decorations
    /// until the extension sets them again). A range starting on a removed line is gone.
    func shifted(editLine: Int, removedLines: Int, addedLines: Int, atLineStart: Bool) -> DecorationItem? {
        let delta = addedLines - removedLines
        guard delta != 0 else { return self }
        func move(_ position: TextPosition) -> TextPosition? {
            if position.line > editLine {
                if position.line <= editLine + removedLines { return nil }
                return TextPosition(line: position.line + delta, character: position.character)
            }
            if position.line == editLine, atLineStart, removedLines == 0 {
                return TextPosition(line: position.line + delta, character: position.character)
            }
            return position
        }
        guard let start = move(range.start) else { return nil }
        let end = move(range.end) ?? TextPosition(line: start.line, character: start.character)
        var copy = self
        copy.range = TextSpan(start: start, end: max(start, end))
        return copy
    }
}
