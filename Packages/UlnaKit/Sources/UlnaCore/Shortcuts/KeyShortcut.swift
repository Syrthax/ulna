import Foundation

/// A key plus modifiers, independent of AppKit/SwiftUI so it can be stored, compared and validated in tests.
public struct KeyShortcut: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1)
        public static let shift = Modifiers(rawValue: 2)
        public static let option = Modifiers(rawValue: 4)
        public static let control = Modifiers(rawValue: 8)
    }

    /// A lowercase character (`"f"`, `"["`, `"`"`) or a name: `up down left right return space tab delete escape f1…f20`.
    public let key: String
    public let modifiers: Modifiers

    public init(_ key: String, _ modifiers: Modifiers = []) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }

    public static let namedKeys: Set<String> = ["up", "down", "left", "right", "return", "space", "tab", "delete", "escape"]

    public var isFunctionKey: Bool {
        guard key.hasPrefix("f"), let number = Int(key.dropFirst()) else { return false }
        return (1...20).contains(number)
    }

    public var isValidKey: Bool {
        key.count == 1 || Self.namedKeys.contains(key) || isFunctionKey
    }

    // MARK: - Storage

    /// `cmd+shift+g`, `ctrl+f12`. `+` itself is written `plus`.
    public var serialized: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("ctrl") }
        if modifiers.contains(.option) { parts.append("opt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("cmd") }
        parts.append(key == "+" ? "plus" : key)
        return parts.joined(separator: "+")
    }

    public init?(serialized text: String) {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard let last = parts.last, !last.isEmpty else { return nil }
        var modifiers: Modifiers = []
        for part in parts.dropLast() {
            switch part {
            case "ctrl": modifiers.insert(.control)
            case "opt": modifiers.insert(.option)
            case "shift": modifiers.insert(.shift)
            case "cmd": modifiers.insert(.command)
            default: return nil
            }
        }
        let shortcut = KeyShortcut(last == "plus" ? "+" : last, modifiers)
        guard shortcut.isValidKey else { return nil }
        self = shortcut
    }

    // MARK: - Display

    public var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + keyGlyph
    }

    private var keyGlyph: String {
        switch key {
        case "up": "↑"
        case "down": "↓"
        case "left": "←"
        case "right": "→"
        case "return": "↩"
        case "space": "Space"
        case "tab": "⇥"
        case "delete": "⌫"
        case "escape": "⎋"
        default: key.uppercased()
        }
    }
}

// MARK: - Validation

public enum ShortcutProblem: Equatable, Sendable {
    case invalid(String)
    case reserved(String)
    case taken(by: ShortcutAction)

    public var message: String {
        switch self {
        case .invalid(let reason): reason
        case .reserved(let owner): "Reserved by macOS (\(owner)). Choose another shortcut."
        case .taken(let action): "Already used by “\(action.title)”. Remove it there first or choose another."
        }
    }
}

public enum ShortcutRules {
    /// Shortcuts macOS or the standard menus own. Ulna doesn't let them be reassigned.
    public static let reserved: [KeyShortcut: String] = {
        let cmd = KeyShortcut.Modifiers.command, shf = KeyShortcut.Modifiers.shift, opt = KeyShortcut.Modifiers.option, ctl = KeyShortcut.Modifiers.control
        let entries: [(KeyShortcut, String)] = [
            (KeyShortcut("q", cmd), "Quit"),
            (KeyShortcut("h", cmd), "Hide"),
            (KeyShortcut("h", [cmd, opt]), "Hide Others"),
            (KeyShortcut("m", cmd), "Minimize"),
            (KeyShortcut(",", cmd), "Settings"),
            (KeyShortcut("c", cmd), "Copy"),
            (KeyShortcut("x", cmd), "Cut"),
            (KeyShortcut("v", cmd), "Paste"),
            (KeyShortcut("a", cmd), "Select All"),
            (KeyShortcut("z", cmd), "Undo"),
            (KeyShortcut("z", [cmd, shf]), "Redo"),
            (KeyShortcut("tab", cmd), "Switch Apps"),
            (KeyShortcut("tab", [cmd, shf]), "Switch Apps"),
            (KeyShortcut("`", cmd), "Switch Windows"),
            (KeyShortcut("`", [cmd, shf]), "Switch Windows"),
            (KeyShortcut("space", cmd), "Spotlight"),
            (KeyShortcut("space", [cmd, opt]), "Spotlight in Finder"),
            (KeyShortcut("space", [cmd, ctl]), "Emoji & Symbols"),
            (KeyShortcut("space", ctl), "Input Source"),
            (KeyShortcut("space", [ctl, opt]), "Input Source"),
            (KeyShortcut("f", [cmd, ctl]), "Full Screen"),
            (KeyShortcut("q", [cmd, ctl]), "Lock Screen"),
            (KeyShortcut("escape", [cmd, opt]), "Force Quit"),
            (KeyShortcut("3", [cmd, shf]), "Screenshot"),
            (KeyShortcut("4", [cmd, shf]), "Screenshot"),
            (KeyShortcut("5", [cmd, shf]), "Screenshot"),
            (KeyShortcut("/", [cmd, shf]), "Help"),
            (KeyShortcut("up", ctl), "Mission Control"),
            (KeyShortcut("down", ctl), "App Exposé"),
            (KeyShortcut("left", ctl), "Move Space Left"),
            (KeyShortcut("right", ctl), "Move Space Right"),
            (KeyShortcut("d", [cmd, opt]), "Show/Hide Dock"),
            (KeyShortcut("n", cmd), "New Window"),
            (KeyShortcut("w", [cmd, opt]), "Close All"),
            (KeyShortcut("w", [cmd, shf]), "Close Window"),
            (KeyShortcut("e", [cmd, shf, opt]), "Eject"),
        ]
        return Dictionary(entries, uniquingKeysWith: { first, _ in first })
    }()

    /// Why `shortcut` can't be a command shortcut at all, if it can't.
    public static func invalidReason(_ shortcut: KeyShortcut) -> String? {
        guard shortcut.isValidKey else { return "That key isn't supported." }
        if shortcut.isFunctionKey { return nil }
        if shortcut.modifiers.isDisjoint(with: [.command, .control, .option]) {
            return "Include ⌘, ⌃ or ⌥ so it doesn't get in the way of typing."
        }
        if shortcut.key == "escape" && shortcut.modifiers == [.control] { return "Escape is used to cancel." }
        return nil
    }

    public static func reservedOwner(_ shortcut: KeyShortcut) -> String? { reserved[shortcut] }
}

/// Defaults plus the user'shf overrides. `overrides[id] == ""` means the user removed the shortcut.
public struct ShortcutMap: Sendable, Equatable {
    public private(set) var overrides: [String: String]

    public init(overrides: [String: String] = [:]) { self.overrides = overrides }

    public init(json: String) {
        let decoded = (try? JSONDecoder().decode([String: String].self, from: Data(json.utf8))) ?? [:]
        self.init(overrides: decoded)
    }

    public var json: String {
        guard let data = try? JSONEncoder().encode(overrides), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    public func shortcut(for action: ShortcutAction) -> KeyShortcut? {
        if let override = overrides[action.rawValue] {
            return override.isEmpty ? nil : KeyShortcut(serialized: override)
        }
        return action.defaultShortcut
    }

    public func isCustomized(_ action: ShortcutAction) -> Bool { overrides[action.rawValue] != nil }

    public func action(using shortcut: KeyShortcut, excluding: ShortcutAction? = nil) -> ShortcutAction? {
        ShortcutAction.allCases.first { $0 != excluding && self.shortcut(for: $0) == shortcut }
    }

    /// nil when `shortcut` may be assigned to `action`.
    public func problem(assigning shortcut: KeyShortcut, to action: ShortcutAction) -> ShortcutProblem? {
        if let reason = ShortcutRules.invalidReason(shortcut) { return .invalid(reason) }
        if let owner = ShortcutRules.reservedOwner(shortcut) { return .reserved(owner) }
        if let other = self.action(using: shortcut, excluding: action) { return .taken(by: other) }
        return nil
    }

    /// Stores the shortcut (or removes it for `nil`). Returns the reason it was refused, leaving the map unchanged.
    @discardableResult
    public mutating func set(_ shortcut: KeyShortcut?, for action: ShortcutAction) -> ShortcutProblem? {
        guard let shortcut else {
            overrides[action.rawValue] = action.defaultShortcut == nil ? nil : ""
            return nil
        }
        if let problem = problem(assigning: shortcut, to: action) { return problem }
        overrides[action.rawValue] = shortcut == action.defaultShortcut ? nil : shortcut.serialized
        return nil
    }

    public mutating func reset(_ action: ShortcutAction) { overrides[action.rawValue] = nil }
    public mutating func resetAll() { overrides = [:] }
}
