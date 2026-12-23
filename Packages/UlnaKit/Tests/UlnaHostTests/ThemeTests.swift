import Foundation
import Testing
import UlnaCore
@testable import UlnaHost

@Suite struct ThemeTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-theme-\(UUID().uuidString)/pub.themes-1.0.0")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("themes"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("icons"), withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, _ url: URL) throws { try text.write(to: url, atomically: true, encoding: .utf8) }

    @Test func listsContributedThemesWithLocalizedLabels() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write("""
        { "name": "themes", "publisher": "pub", "version": "1.0.0", "contributes": {
          "themes": [{ "label": "%dark%", "uiTheme": "vs-dark", "path": "./themes/dark.json" },
                     { "label": "Paper", "uiTheme": "vs", "path": "./themes/light.json" },
                     { "label": "Escape", "uiTheme": "vs", "path": "../../outside.json" }],
          "iconThemes": [{ "id": "pub-icons", "label": "Pub Icons", "path": "./themes/icons.json" }] } }
        """, root.appendingPathComponent("package.json"))
        try write(#"{ "dark": "Midnight" }"#, root.appendingPathComponent("package.nls.json"))
        let installed = ExtensionStore(root: root.deletingLastPathComponent()).installed()
        let colours = ThemeContribution.contributions(.color, in: installed)
        #expect(colours.map(\.label) == ["Midnight", "Paper"])
        #expect(colours.map(\.isDark) == [true, false])
        #expect(colours.first?.id == "pub.themes/%dark%")
        #expect(ThemeContribution.contributions(.icon, in: installed).map(\.id) == ["pub.themes/pub-icons"])
    }

    @Test func mapsTokenColoursOntoTokenKinds() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write("""
        { "type": "dark", "colors": { "editor.background": "#101010", "editor.foreground": "#eeeeee" },
          // comments and trailing commas, as VS Code allows
          "tokenColors": [ { "scope": ["comment"], "settings": { "foreground": "#5c6370", "fontStyle": "italic" } }, ] }
        """, root.appendingPathComponent("themes/base.json"))
        try write("""
        { "include": "./base.json", "colors": { "editor.background": "#282c34" },
          "tokenColors": [
            { "scope": "keyword", "settings": { "foreground": "#c678dd" } },
            { "scope": "keyword.control", "settings": { "foreground": "#ff00ff" } },
            { "scope": "storage.type, storage.modifier", "settings": { "foreground": "#c678dd" } },
            { "scope": "source.js keyword.control", "settings": { "foreground": "#000000" } },
            { "scope": "string", "settings": { "foreground": "#98c379" } },
            { "scope": "entity.name.function", "settings": { "foreground": "#61afef", "fontStyle": "bold" } },
          ] }
        """, root.appendingPathComponent("themes/dark.json"))
        let theme = try #require(ColorThemeData.load(root.appendingPathComponent("themes/dark.json"), isDark: false))
        #expect(theme.isDark)
        #expect(theme.colors["editor.background"] == "#282c34")    // This file wins over the include.
        #expect(theme.colors["editor.foreground"] == "#eeeeee")    // Inherited.
        #expect(theme.tokens[.control]?.color == "#ff00ff")       // The more specific selector; the scoped one is ignored.
        #expect(theme.tokens[.keyword]?.color == "#c678dd")
        #expect(theme.tokens[.comment]?.italic == true)
        #expect(theme.tokens[.function]?.bold == true)
        #expect(theme.tokens[.string]?.color == "#98c379")
        #expect(theme.tokens[.number] == nil)
    }

    @Test func resolvesFileAndFolderIcons() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        try write("""
        { "iconDefinitions": { "_file": { "iconPath": "../icons/file.svg" }, "_folder": { "iconPath": "../icons/folder.svg" },
            "_folder_open": { "iconPath": "../icons/folder-open.svg" }, "_ts": { "iconPath": "../icons/ts.svg" },
            "_test": { "iconPath": "../icons/test.svg" }, "_pkg": { "iconPath": "../icons/npm.svg" }, "_src": { "iconPath": "../icons/src.svg" },
            "_py": { "iconPath": "../icons/python.svg" }, "_evil": { "iconPath": "../../../../etc/passwd" }, "_font": { "fontCharacter": "\\\\E001" } },
          "file": "_file", "folder": "_folder", "folderExpanded": "_folder_open",
          "fileExtensions": { "ts": "_ts", "test.ts": "_test", "evil": "_evil" }, "fileNames": { "Package.json": "_pkg" },
          "folderNames": { "src": "_src" }, "languageIds": { "python": "_py" },
          "light": { "fileExtensions": { "ts": "_test" } } }
        """, root.appendingPathComponent("themes/icons.json"))
        let file = root.appendingPathComponent("themes/icons.json")
        let theme = try #require(IconThemeData.load(file, extensionDirectory: root, dark: true))
        let icons = root.resolvingSymlinksInPath().appendingPathComponent("icons")
        #expect(theme.icon(forFile: "main.ts", languageID: nil) == icons.appendingPathComponent("ts.svg"))
        #expect(theme.icon(forFile: "app.test.ts", languageID: nil) == icons.appendingPathComponent("test.svg"))
        #expect(theme.icon(forFile: "package.json", languageID: nil) == icons.appendingPathComponent("npm.svg"))
        #expect(theme.icon(forFile: "script", languageID: "python") == icons.appendingPathComponent("python.svg"))
        #expect(theme.icon(forFile: "README", languageID: nil) == icons.appendingPathComponent("file.svg"))
        #expect(theme.icon(forFile: "x.evil", languageID: nil) == icons.appendingPathComponent("file.svg"))   // Outside the extension: ignored.
        #expect(theme.icon(forFolder: "SRC", expanded: false) == icons.appendingPathComponent("src.svg"))
        #expect(theme.icon(forFolder: "lib", expanded: true) == icons.appendingPathComponent("folder-open.svg"))
        let light = try #require(IconThemeData.load(file, extensionDirectory: root, dark: false))
        #expect(light.icon(forFile: "main.ts", languageID: nil) == icons.appendingPathComponent("test.svg"))
    }

    /// The real files, when the test machine has them installed in the scratch folder used for app testing.
    @Test func loadsRealThemesWhenPresent() throws {
        let root = URL(fileURLWithPath: "/private/tmp/claude-501/s/380132758727/scratchpad/ext-root")
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let installed = ExtensionStore(root: root).installed()
        for theme in ThemeContribution.contributions(.color, in: installed) {
            let data = try #require(ColorThemeData.load(theme.file, isDark: theme.isDark), "\(theme.label)")
            #expect(data.colors["editor.background"] != nil, "\(theme.label)")
            #expect(data.tokens.count >= 8, "\(theme.label): \(data.tokens.keys)")
        }
        for theme in ThemeContribution.contributions(.icon, in: installed) {
            let data = try #require(IconThemeData.load(theme.file, extensionDirectory: theme.extensionDirectory, dark: true))
            let icon = try #require(data.icon(forFile: "main.ts", languageID: "typescript"))
            #expect(FileManager.default.fileExists(atPath: icon.path))
            print("THEME", theme.label, data.definitions.count, icon.lastPathComponent)
        }
    }
}
