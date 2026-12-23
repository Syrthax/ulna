import AppKit
import Observation
import UlnaCore
import UlnaHost

/// Colour and file icon themes contributed by installed extensions, and the ones the user picked.
/// Shared by every window; editors listen for `didChange` and re-apply their colours.
@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()
    /// The selected colour theme's kind once the store exists (nil before, and with no theme). Read by
    /// `Preferences.applyAppearance` without creating the store.
    private(set) static var currentThemeIsDark: Bool?
    static let didChange = Notification.Name("dev.ulna.themeChanged")

    private(set) var colorThemes: [ThemeContribution] = []
    private(set) var iconThemes: [ThemeContribution] = []
    private(set) var colorTheme: ColorThemeData?
    private(set) var iconTheme: IconThemeData?
    /// Bumped on every change, for views that draw icons.
    private(set) var revision = 0

    @ObservationIgnored private var tokenColors: [TokenKind: NSColor] = [:]
    @ObservationIgnored private var images: [URL: NSImage] = [:]
    @ObservationIgnored private var loaded: (color: String, icon: String, dark: Bool)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        reload()
        let refresh: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { ThemeStore.shared.reloadIfNeeded() } }
        let rescan: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { ThemeStore.shared.reload() } }
        observers = [
            NotificationCenter.default.addObserver(forName: PreferencesObserver.didChange, object: nil, queue: .main, using: refresh),
            NotificationCenter.default.addObserver(forName: .ulnaExtensionsChanged, object: nil, queue: .main, using: rescan),
            DistributedNotificationCenter.default().addObserver(forName: .init("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main, using: refresh),
        ]
    }

    var selectedColorThemeLabel: String? { colorThemes.first { $0.id == Preferences.colorTheme }?.label }

    /// The appearance icons are drawn for (an icon theme may have light variants).
    private var isDark: Bool {
        if let theme = colorThemes.first(where: { $0.id == Preferences.colorTheme }) { return theme.isDark }
        switch Preferences.appearance {
        case .dark: return true
        case .light: return false
        case .system: return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        }
    }

    private func reloadIfNeeded() {
        guard let loaded, loaded == (Preferences.colorTheme, Preferences.iconTheme, isDark) else {
            reload()
            return
        }
    }

    /// Rescans installed extensions and loads the selected themes. A theme whose extension was removed falls back
    /// to the default silently.
    func reload() {
        let installed = ExtensionStore().installed()
        colorThemes = ThemeContribution.contributions(.color, in: installed).sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
        iconThemes = ThemeContribution.contributions(.icon, in: installed).sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
        let colour = colorThemes.first { $0.id == Preferences.colorTheme }
        colorTheme = colour.flatMap { ColorThemeData.load($0.file, isDark: $0.isDark) }
        tokenColors = (colorTheme?.tokens ?? [:]).compactMapValues { RGBA(css: $0.color)?.nsColor }
        let icon = iconThemes.first { $0.id == Preferences.iconTheme }
        iconTheme = icon.flatMap { IconThemeData.load($0.file, extensionDirectory: $0.extensionDirectory, dark: isDark) }
        images = [:]
        loaded = (Preferences.colorTheme, Preferences.iconTheme, isDark)
        revision += 1
        Self.currentThemeIsDark = colorTheme?.isDark
        Preferences.applyAppearance(themeIsDark: colorTheme?.isDark)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    // MARK: - Colours

    func color(_ key: String) -> NSColor? {
        colorTheme?.colors[key].flatMap { RGBA(css: $0) }?.nsColor
    }

    func tokenColor(_ kind: TokenKind) -> NSColor? { tokenColors[kind] }

    // MARK: - Icons

    func fileIcon(for url: URL) -> NSImage? {
        guard let iconTheme else { return nil }
        let language = LanguageID.detect(for: url)
        return image(iconTheme.icon(forFile: url.lastPathComponent, languageID: language == .plaintext ? nil : language.rawValue))
    }

    func folderIcon(named name: String, expanded: Bool) -> NSImage? {
        guard let iconTheme else { return nil }
        return image(iconTheme.icon(forFolder: name, expanded: expanded))
    }

    private func image(_ url: URL?) -> NSImage? {
        guard let url else { return nil }
        if let cached = images[url] { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        if images.count > 2000 { images = [:] }
        images[url] = image
        return image
    }
}
