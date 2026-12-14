import AppKit
import SwiftUI
import UlnaCore

/// The user's keyboard shortcuts, persisted as JSON in `UserDefaults`. Views bind to `defaultsKey` with
/// `@AppStorage` so a change in Settings re-evaluates the menus immediately.
enum ShortcutStore {
    static let defaultsKey = "keyboard.shortcuts"

    static var map: ShortcutMap { ShortcutMap(json: UserDefaults.standard.string(forKey: defaultsKey) ?? "") }

    static func shortcut(for action: ShortcutAction) -> KeyShortcut? { map.shortcut(for: action) }

    /// "⇧⌘G", or "" when unassigned. For tooltips and the palette.
    static func display(_ action: ShortcutAction) -> String { shortcut(for: action)?.display ?? "" }

    static func save(_ map: ShortcutMap) {
        UserDefaults.standard.set(map.overrides.isEmpty ? "" : map.json, forKey: defaultsKey)
    }
}

extension KeyShortcut {
    var swiftUI: KeyboardShortcut? {
        guard let equivalent = keyEquivalent else { return nil }
        var flags: EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return KeyboardShortcut(equivalent, modifiers: flags)
    }

    private var keyEquivalent: KeyEquivalent? {
        switch key {
        case "up": return .upArrow
        case "down": return .downArrow
        case "left": return .leftArrow
        case "right": return .rightArrow
        case "return": return .return
        case "space": return .space
        case "tab": return .tab
        case "delete": return .delete
        case "escape": return .escape
        default:
            if isFunctionKey, let number = Int(key.dropFirst()),
               let scalar = UnicodeScalar(UInt32(Int(NSF1FunctionKey) + number - 1)) {
                return KeyEquivalent(Character(scalar))
            }
            return key.count == 1 ? KeyEquivalent(Character(key)) : nil
        }
    }

    /// Reads a shortcut from a key-down event while recording. nil for a bare modifier or an unknown key.
    init?(event: NSEvent) {
        var modifiers: Modifiers = []
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }

        if let named = Self.keyCodes[event.keyCode] {
            self.init(named, modifiers)
            return
        }
        // Option changes the produced character (⌥F → ƒ), so ask for the key without modifiers and undo Shift.
        guard let raw = event.charactersIgnoringModifiers?.lowercased(), raw.count == 1 else { return nil }
        let base = Self.unshifted[raw] ?? raw
        guard let scalar = base.unicodeScalars.first, scalar.value >= 0x21, scalar.value < 0x7F else { return nil }
        self.init(base, modifiers)
    }

    private static let unshifted: [String: String] = [
        "{": "[", "}": "]", "|": "\\", "<": ",", ">": ".", "?": "/", ":": ";", "\"": "'", "+": "=", "_": "-", "~": "`",
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
    ]

    private static let keyCodes: [UInt16: String] = [
        36: "return", 76: "return", 48: "tab", 49: "space", 51: "delete", 53: "escape",
        123: "left", 124: "right", 125: "down", 126: "up",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9",
        109: "f10", 103: "f11", 111: "f12", 105: "f13", 107: "f14", 113: "f15", 106: "f16", 64: "f17", 79: "f18", 80: "f19", 90: "f20",
    ]
}

extension View {
    /// Applies the user's current shortcut for `action` (or none if they removed it).
    func shortcut(_ action: ShortcutAction, in map: ShortcutMap) -> some View {
        keyboardShortcut(map.shortcut(for: action)?.swiftUI)
    }
}
