import AppKit

/// Editor colours. Dynamic, so they follow the system appearance with no extra code.
/// Defaults approximate VS Code's Dark Modern / Light Modern; full VS Code theme loading builds on this.
@MainActor
struct EditorTheme {
    var font: NSFont
    var background: NSColor
    var foreground: NSColor
    var lineNumber: NSColor
    var activeLineNumber: NSColor
    var currentLine: NSColor
    var selection: NSColor
    var cursor: NSColor

    /// Defaults with the user's font size from Settings.
    static func current() -> EditorTheme {
        var theme = standard
        theme.font = Preferences.editorFont()
        // An extension's colour theme, where it says something; Ulna's colours fill the gaps.
        let store = ThemeStore.shared
        guard store.colorTheme != nil else { return theme }
        theme.background = store.color("editor.background") ?? theme.background
        theme.foreground = store.color("editor.foreground") ?? store.color("foreground") ?? theme.foreground
        theme.lineNumber = store.color("editorLineNumber.foreground") ?? theme.lineNumber
        theme.activeLineNumber = store.color("editorLineNumber.activeForeground") ?? theme.foreground
        theme.currentLine = store.color("editor.lineHighlightBackground") ?? theme.currentLine
        theme.selection = store.color("editor.selectionBackground") ?? theme.selection
        theme.cursor = store.color("editorCursor.foreground") ?? theme.foreground
        return theme
    }

    static let standard = EditorTheme(
        font: .monospacedSystemFont(ofSize: 13, weight: .regular),
        background: .dynamic(light: 0xFFFFFF, dark: 0x1F1F1F),
        foreground: .dynamic(light: 0x3B3B3B, dark: 0xCCCCCC),
        lineNumber: .dynamic(light: 0x8B8B8B, dark: 0x6E7681),
        activeLineNumber: .dynamic(light: 0x171184, dark: 0xCCCCCC),
        currentLine: .dynamic(light: 0x000000, dark: 0xFFFFFF, alpha: 0.04),
        selection: .dynamic(light: 0xADD6FF, dark: 0x264F78),
        cursor: .dynamic(light: 0x000000, dark: 0xAEAFAD)
    )
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func dynamic(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: alpha)
        }
    }
}
