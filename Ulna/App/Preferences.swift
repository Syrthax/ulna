import AppKit
import Observation

/// Every user setting: its key, default and allowed range, in one place. Values live in `UserDefaults` (so
/// `@AppStorage` in Settings binds to the same keys) and are always read through here, clamped, so a bad value
/// written by hand can never break the editor.
enum Preferences {
    enum Key {
        static let appearance = "app.appearance"
        /// `publisher.name/label` of an extension's colour theme; empty for Ulna's own colours.
        static let colorTheme = "workbench.colorThemeID"
        /// `publisher.name/id` of an extension's file icon theme; empty for Ulna's own icons.
        static let iconTheme = "workbench.iconThemeID"
        static let fontName = "editor.fontName"
        static let fontSize = "editor.fontSize"
        static let tabSize = "editor.tabSize"
        static let insertSpaces = "editor.insertSpaces"
        static let autoClosePairs = "editor.autoClosePairs"
        static let suggestOnType = "editor.suggestOnType"
        static let autoInstallServers = "editor.autoInstallServers"
        static let lineNumbers = "editor.lineNumbers"
        static let breadcrumbs = "editor.breadcrumbs"
        static let inlineBlame = "editor.inlineBlame"
        static let inlayHints = "editor.inlayHints"
        static let codeLens = "editor.codeLens"
        static let stickyScroll = "editor.stickyScroll"
        static let minimap = "editor.minimap"
        static let formatOnSave = "editor.formatOnSave"
        static let wordWrap = "editor.wordWrap"
        static let hoverInfo = "editor.hoverInfo"
        static let clickToOpenCall = "editor.clickToOpenCall"
        static let terminalFontSize = "terminal.fontSize"
        static let optionAsMeta = "terminal.optionAsMeta"
        static let clearBeforeRun = "run.clearTerminal"
        static let errorNotifications = "run.errorNotifications"
        static let notificationSeconds = "run.notificationSeconds"
        static let aiProvider = "ai.provider"
        /// Per-provider settings are stored under `ai.model.<provider>` / `ai.endpoint.<provider>`; keys live in the Keychain.
        static let aiModelPrefix = "ai.model."
        static let aiEndpointPrefix = "ai.endpoint."
    }

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    static var defaults: [String: Any] { [
        Key.appearance: Appearance.system.rawValue,
        Key.fontName: "",
        Key.fontSize: 13.0,
        Key.tabSize: 4,
        Key.insertSpaces: true,
        Key.autoClosePairs: true,
        Key.suggestOnType: true,
        Key.autoInstallServers: true,
        Key.minimap: true,
        Key.lineNumbers: true,
        Key.breadcrumbs: true,
        Key.inlineBlame: true,
        Key.inlayHints: true,
        Key.codeLens: true,
        Key.stickyScroll: true,
        Key.formatOnSave: false,
        Key.wordWrap: true,
        Key.hoverInfo: true,
        Key.clickToOpenCall: true,
        Key.terminalFontSize: 12.0,
        Key.optionAsMeta: false,
        Key.clearBeforeRun: false,
        Key.errorNotifications: true,
        Key.notificationSeconds: 8.0,
        Key.aiProvider: "appleFoundationModel",
    ] }

    static let fontSizes: ClosedRange<Double> = 9...32
    static let notificationRange: ClosedRange<Double> = 3...30

    static var store: UserDefaults { .standard }

    static func register() { store.register(defaults: defaults) }

    static var minimap: Bool { store.bool(forKey: Key.minimap) }
    static var colorTheme: String { store.string(forKey: Key.colorTheme) ?? "" }
    static var iconTheme: String { store.string(forKey: Key.iconTheme) ?? "" }
    static var appearance: Appearance { Appearance(rawValue: store.string(forKey: Key.appearance) ?? "") ?? .system }
    /// Empty means the system monospaced font (SF Mono).
    static var fontName: String { store.string(forKey: Key.fontName) ?? "" }
    static var fontSize: Double { clamp(store.double(forKey: Key.fontSize), fontSizes, fallback: 13) }
    static var tabSize: Int { clamp(store.integer(forKey: Key.tabSize), 1...8, fallback: 4) }
    static var insertSpaces: Bool { store.bool(forKey: Key.insertSpaces) }
    static var autoClosePairs: Bool { store.bool(forKey: Key.autoClosePairs) }
    static var suggestOnType: Bool { store.bool(forKey: Key.suggestOnType) }
    static var autoInstallServers: Bool { store.bool(forKey: Key.autoInstallServers) }
    static var lineNumbers: Bool { store.bool(forKey: Key.lineNumbers) }
    static var inlineBlame: Bool { store.bool(forKey: Key.inlineBlame) }
    static var inlayHints: Bool { store.bool(forKey: Key.inlayHints) }
    static var codeLens: Bool { store.bool(forKey: Key.codeLens) }
    static var formatOnSave: Bool { store.bool(forKey: Key.formatOnSave) }
    static var wordWrap: Bool { store.bool(forKey: Key.wordWrap) }
    static var hoverInfo: Bool { store.bool(forKey: Key.hoverInfo) }
    static var clickToOpenCall: Bool { store.bool(forKey: Key.clickToOpenCall) }
    static var terminalFontSize: Double { clamp(store.double(forKey: Key.terminalFontSize), fontSizes, fallback: 12) }
    static var optionAsMeta: Bool { store.bool(forKey: Key.optionAsMeta) }
    static var clearBeforeRun: Bool { store.bool(forKey: Key.clearBeforeRun) }
    static var errorNotifications: Bool { store.bool(forKey: Key.errorNotifications) }
    static var notificationSeconds: Double {
        clamp(store.double(forKey: Key.notificationSeconds), notificationRange, fallback: 8)
    }
    static var aiProvider: String { store.string(forKey: Key.aiProvider) ?? "appleFoundationModel" }
    static func aiModel(for provider: String) -> String { store.string(forKey: Key.aiModelPrefix + provider) ?? "" }
    static func aiEndpoint(for provider: String) -> String { store.string(forKey: Key.aiEndpointPrefix + provider) ?? "" }
    static func aiAPIKey(for provider: String) -> String { AIKeychain.read(account: provider) ?? "" }

    /// The editor font: the chosen family if it's installed, else SF Mono.
    static func editorFont(size: Double = fontSize) -> NSFont {
        if !fontName.isEmpty, let font = NSFont(name: fontName, size: size)
            ?? NSFontManager.shared.font(withFamily: fontName, traits: [], weight: 5, size: size) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Installed fixed-width font families, for the Settings picker.
    static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        let fixed = Set(manager.availableFontNames(with: .fixedPitchFontMask) ?? [])
        return manager.availableFontFamilies.filter { family in
            guard !family.hasPrefix("."), let members = manager.availableMembers(ofFontFamily: family) else { return false }
            return members.contains { ($0.first as? String).map(fixed.contains) ?? false }
        }
    }

    /// A colour theme sets the whole app's appearance to its own (a dark theme in a light window looks broken).
    @MainActor static func applyAppearance(themeIsDark: Bool? = nil) {
        if let dark = themeIsDark ?? ThemeStore.currentThemeIsDark {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            return
        }
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private static func clamp<T: Comparable>(_ value: T, _ range: ClosedRange<T>, fallback: T) -> T {
        range.contains(value) ? value : fallback
    }
}

/// Tells interested parts of the app when a setting they use changed. `UserDefaults` posts a change for every
/// write (terminal height, recent folders…), so this compares a snapshot and only fires on real changes.
@MainActor
final class PreferencesObserver {
    static let shared = PreferencesObserver()

    struct Snapshot: Equatable {
        var appearance = Preferences.appearance
        var colorTheme = Preferences.colorTheme
        var iconTheme = Preferences.iconTheme
        var fontName = Preferences.fontName
        var fontSize = Preferences.fontSize
        var tabSize = Preferences.tabSize
        var insertSpaces = Preferences.insertSpaces
        var lineNumbers = Preferences.lineNumbers
        var minimap = Preferences.minimap
        var terminalFontSize = Preferences.terminalFontSize
        var optionAsMeta = Preferences.optionAsMeta
    }

    static let didChange = Notification.Name("UlnaPreferencesDidChange")

    private var last = Snapshot()
    private var observer: NSObjectProtocol?

    func start() {
        guard observer == nil else { return }
        Preferences.applyAppearance()
        last = Snapshot()
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    private func check() {
        let now = Snapshot()
        guard now != last else { return }
        if now.appearance != last.appearance { Preferences.applyAppearance() }
        last = now
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
