import Foundation
import UlnaHost

extension WorkspaceModel {
    /// A palette list of installed themes; picking one applies it at once (and is kept in Settings).
    func pickTheme(_ kind: ThemeContribution.Kind) {
        let store = ThemeStore.shared
        store.reload()
        let themes = kind == .color ? store.colorThemes : store.iconThemes
        let key = kind == .color ? Preferences.Key.colorTheme : Preferences.Key.iconTheme
        let current = kind == .color ? Preferences.colorTheme : Preferences.iconTheme
        guard !themes.isEmpty else {
            say(
                kind == .color ? "No colour themes installed" : "No file icon themes installed",
                "Install one from the Extensions sidebar, for example \(kind == .color ? "One Dark Pro or Dracula" : "Material Icon Theme")."
            )
            return
        }
        let builtIn = PickerItem(
            id: 0, title: kind == .color ? "Ulna (follows Appearance)" : "Ulna", detail: current.isEmpty ? "current" : "built in",
            symbol: current.isEmpty ? "checkmark" : "circle", action: { UserDefaults.standard.set("", forKey: key) }
        )
        let items = [builtIn] + themes.enumerated().map { index, theme in
            PickerItem(
                id: index + 1, title: theme.label, detail: theme.id == current ? "current · \(theme.extensionName)" : theme.extensionName,
                symbol: theme.id == current ? "checkmark" : (kind == .color ? (theme.isDark ? "moon" : "sun.max") : "photo"),
                action: { UserDefaults.standard.set(theme.id, forKey: key) }
            )
        }
        picker = PalettePicker(prompt: kind == .color ? "Choose a colour theme" : "Choose a file icon theme", items: items)
        palette = .picker
    }
}
