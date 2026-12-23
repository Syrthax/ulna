import Foundation
import UlnaCore

/// A colour or file icon theme an installed extension contributes (`contributes.themes` / `contributes.iconThemes`).
public struct ThemeContribution: Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: Sendable { case color, icon }

    /// `publisher.name/label` for colour themes, `publisher.name/id` for icon themes: stable across updates.
    public let id: String
    public let label: String
    public let extensionName: String
    public let file: URL
    /// The extension's folder: everything the theme points at must be inside it.
    public let extensionDirectory: URL
    /// Colour themes: whether it's a dark theme (`vs-dark`, `hc-black`).
    public let isDark: Bool

    public static func contributions(_ kind: Kind, in extensions: [InstalledExtension]) -> [ThemeContribution] {
        extensions.flatMap { item -> [ThemeContribution] in
            guard let data = try? Data(contentsOf: item.directory.appendingPathComponent("package.json")),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let contributes = json["contributes"] as? [String: Any],
                  let list = contributes[kind == .color ? "themes" : "iconThemes"] as? [[String: Any]] else { return [] }
            let strings = localizedStrings(in: item.directory)
            return list.compactMap { entry in
                guard let path = entry["path"] as? String else { return nil }
                let directory = item.directory.resolvingSymlinksInPath()
                let file = directory.appendingPathComponent(path).standardizedFileURL
                // Never read outside the extension's own folder.
                guard file.path.hasPrefix(directory.path + "/") else { return nil }
                let rawLabel = (entry["label"] as? String) ?? (entry["id"] as? String) ?? file.deletingPathExtension().lastPathComponent
                let label = localize(rawLabel, strings)
                let key = (entry["id"] as? String) ?? rawLabel
                let ui = (entry["uiTheme"] as? String) ?? "vs-dark"
                return ThemeContribution(
                    id: "\(item.id)/\(key)", label: label, extensionName: item.displayName, file: file,
                    extensionDirectory: directory, isDark: ui == "vs-dark" || ui == "hc-black"
                )
            }
        }
    }

    private static func localizedStrings(in folder: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("package.nls.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return json.compactMapValues { value in
            if let text = value as? String { return text }
            return (value as? [String: Any])?["message"] as? String
        }
    }

    private static func localize(_ text: String, _ strings: [String: String]) -> String {
        guard text.count > 2, text.hasPrefix("%"), text.hasSuffix("%") else { return text }
        return strings[String(text.dropFirst().dropLast())] ?? text
    }
}

/// A VS Code colour theme reduced to what Ulna's editor draws: editor colours and a colour per token kind.
public struct ColorThemeData: Equatable, Sendable {
    public var isDark: Bool
    /// Workbench colours by VS Code name (`editor.background`), as CSS strings.
    public var colors: [String: String]
    /// Token colours by Ulna token kind, as CSS strings, with whether they're italic/bold.
    public var tokens: [TokenKind: (color: String, italic: Bool, bold: Bool)]

    public static func == (lhs: ColorThemeData, rhs: ColorThemeData) -> Bool {
        lhs.isDark == rhs.isDark && lhs.colors == rhs.colors
            && lhs.tokens.mapValues { "\($0.color)\($0.italic)\($0.bold)" } == rhs.tokens.mapValues { "\($0.color)\($0.italic)\($0.bold)" }
    }

    struct Rule {
        var selector: String
        var foreground: String?
        var fontStyle: String?
    }

    /// Loads a theme file and the files it `include`s (and `.tmTheme` token colours).
    public static func load(_ file: URL, isDark: Bool) -> ColorThemeData? {
        var colors: [String: String] = [:]
        var rules: [Rule] = []
        var seen: Set<URL> = []
        var dark = isDark
        guard read(file, colors: &colors, rules: &rules, isDark: &dark, seen: &seen, depth: 0) else { return nil }
        return ColorThemeData(isDark: dark, colors: colors, tokens: resolveTokens(rules))
    }

    private static func read(_ file: URL, colors: inout [String: String], rules: inout [Rule], isDark: inout Bool, seen: inout Set<URL>, depth: Int) -> Bool {
        let file = file.standardizedFileURL
        guard depth < 6, !seen.contains(file), let data = try? Data(contentsOf: file), data.count < 8_000_000 else { return false }
        seen.insert(file)
        if file.pathExtension.lowercased() == "tmtheme" {
            rules += plistRules(data)
            return true
        }
        guard let text = String(data: data, encoding: .utf8),
              let cleaned = TaskScanner.stripJSONC(text).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any] else { return false }
        // Included themes first, so this file's own values win.
        if let include = json["include"] as? String {
            _ = read(file.deletingLastPathComponent().appendingPathComponent(include), colors: &colors, rules: &rules, isDark: &isDark, seen: &seen, depth: depth + 1)
        }
        if let type = json["type"] as? String { isDark = type == "dark" || type == "hc" || type == "hcDark" }
        for (key, value) in (json["colors"] as? [String: Any]) ?? [:] {
            if let color = value as? String { colors[key] = color }
        }
        if let path = json["tokenColors"] as? String {
            _ = read(file.deletingLastPathComponent().appendingPathComponent(path), colors: &colors, rules: &rules, isDark: &isDark, seen: &seen, depth: depth + 1)
        } else {
            rules += jsonRules(json["tokenColors"] as? [[String: Any]] ?? [])
        }
        return true
    }

    private static func jsonRules(_ list: [[String: Any]]) -> [Rule] {
        list.flatMap { entry -> [Rule] in
            let settings = entry["settings"] as? [String: Any] ?? [:]
            let foreground = settings["foreground"] as? String
            let fontStyle = settings["fontStyle"] as? String
            guard foreground != nil || fontStyle != nil else { return [] }
            let scopes: [String]
            if let list = entry["scope"] as? [String] {
                scopes = list
            } else if let text = entry["scope"] as? String {
                scopes = text.split(separator: ",").map(String.init)
            } else {
                return []   // The global settings entry (editor colours in old themes).
            }
            return scopes.map { Rule(selector: $0.trimmingCharacters(in: .whitespacesAndNewlines), foreground: foreground, fontStyle: fontStyle) }
        }
    }

    private static func plistRules(_ data: Data) -> [Rule] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let settings = plist["settings"] as? [[String: Any]] else { return [] }
        return jsonRules(settings)
    }

    /// The TextMate scopes each of Ulna's token kinds stands for, most specific first.
    static let scopes: [TokenKind: [String]] = [
        .keyword: ["storage.type", "storage.modifier", "keyword"],
        .control: ["keyword.control", "keyword"],
        .type: ["entity.name.type", "support.type", "storage.type"],
        .function: ["entity.name.function", "support.function"],
        .string: ["string.quoted", "string"],
        .escape: ["constant.character.escape"],
        .number: ["constant.numeric"],
        .comment: ["comment.line", "comment"],
        .preprocessor: ["keyword.control.directive", "meta.preprocessor", "keyword.control"],
        .constant: ["constant.language", "constant"],
        .constantName: ["variable.other.constant", "constant.other", "constant"],
        .variable: ["variable.other.readwrite", "variable"],
        .property: ["variable.other.property", "support.type.property-name", "variable.other.object.property", "variable"],
        .tag: ["entity.name.tag"],
        .attribute: ["entity.other.attribute-name"],
        .selector: ["entity.other.attribute-name.class.css", "entity.name.tag.css", "entity.other.attribute-name"],
        .punctuation: ["punctuation.definition.tag", "punctuation"],
        .regex: ["string.regexp"],
        .heading: ["markup.heading", "entity.name.section"],
        .link: ["markup.underline.link", "string.other.link"],
    ]

    static func resolveTokens(_ rules: [Rule]) -> [TokenKind: (color: String, italic: Bool, bold: Bool)] {
        var result: [TokenKind: (color: String, italic: Bool, bold: Bool)] = [:]
        for (kind, candidates) in scopes {
            for scope in candidates {
                guard let rule = bestRule(for: scope, in: rules), let color = rule.foreground else { continue }
                let style = rule.fontStyle?.lowercased() ?? ""
                result[kind] = (color, style.contains("italic"), style.contains("bold"))
                break
            }
        }
        return result
    }

    /// The most specific plain selector matching `scope` (`keyword` matches `keyword.control`); later rules win ties.
    /// Selectors that only apply inside another scope (`source.js keyword`) or exclude one are not used.
    static func bestRule(for scope: String, in rules: [Rule]) -> Rule? {
        var best: (rule: Rule, depth: Int)?
        for rule in rules where rule.foreground != nil {
            let selector = rule.selector
            guard !selector.isEmpty, !selector.contains(" "), !selector.hasPrefix("-") else { continue }
            guard scope == selector || scope.hasPrefix(selector + ".") else { continue }
            let depth = selector.split(separator: ".").count
            if best == nil || depth >= (best?.depth ?? 0) { best = (rule, depth) }
        }
        return best?.rule
    }
}

/// A VS Code file icon theme (`iconDefinitions` and the maps that point into them), with paths resolved.
public struct IconThemeData: Equatable, Sendable {
    public var definitions: [String: URL]
    public var file: String?
    public var folder: String?
    public var folderExpanded: String?
    public var fileExtensions: [String: String]
    public var fileNames: [String: String]
    public var folderNames: [String: String]
    public var folderNamesExpanded: [String: String]
    public var languageIds: [String: String]

    public static func load(_ file: URL, extensionDirectory: URL, dark: Bool) -> IconThemeData? {
        guard let data = try? Data(contentsOf: file), data.count < 20_000_000,
              let text = String(data: data, encoding: .utf8),
              let cleaned = TaskScanner.stripJSONC(text).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: cleaned) as? [String: Any] else { return nil }
        let base = file.resolvingSymlinksInPath().deletingLastPathComponent()
        let root = extensionDirectory.resolvingSymlinksInPath().path + "/"
        var definitions: [String: URL] = [:]
        for (id, value) in (json["iconDefinitions"] as? [String: Any]) ?? [:] {
            guard let path = (value as? [String: Any])?["iconPath"] as? String else { continue }   // Font glyphs aren't drawn.
            let url = base.appendingPathComponent(path).standardizedFileURL
            guard url.path.hasPrefix(root) else { continue }   // Never outside the extension.
            definitions[id] = url
        }
        func strings(_ object: Any?) -> [String: String] {
            ((object as? [String: Any]) ?? [:]).compactMapValues { $0 as? String }
        }
        var theme = IconThemeData(
            definitions: definitions, file: json["file"] as? String, folder: json["folder"] as? String,
            folderExpanded: json["folderExpanded"] as? String,
            fileExtensions: lowercasedKeys(strings(json["fileExtensions"])), fileNames: lowercasedKeys(strings(json["fileNames"])),
            folderNames: lowercasedKeys(strings(json["folderNames"])), folderNamesExpanded: lowercasedKeys(strings(json["folderNamesExpanded"])),
            languageIds: strings(json["languageIds"])
        )
        if !dark, let light = json["light"] as? [String: Any] {
            theme.file = light["file"] as? String ?? theme.file
            theme.folder = light["folder"] as? String ?? theme.folder
            theme.folderExpanded = light["folderExpanded"] as? String ?? theme.folderExpanded
            theme.fileExtensions.merge(lowercasedKeys(strings(light["fileExtensions"]))) { $1 }
            theme.fileNames.merge(lowercasedKeys(strings(light["fileNames"]))) { $1 }
            theme.folderNames.merge(lowercasedKeys(strings(light["folderNames"]))) { $1 }
            theme.folderNamesExpanded.merge(lowercasedKeys(strings(light["folderNamesExpanded"]))) { $1 }
            theme.languageIds.merge(strings(light["languageIds"])) { $1 }
        }
        return theme
    }

    private static func lowercasedKeys(_ map: [String: String]) -> [String: String] {
        Dictionary(map.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// File name first, then the longest matching extension (`test.ts` before `ts`), then the language, then the default.
    public func icon(forFile name: String, languageID: String?) -> URL? {
        let lower = name.lowercased()
        if let id = fileNames[lower], let url = definitions[id] { return url }
        var parts = lower.split(separator: ".", omittingEmptySubsequences: false).dropFirst()
        while !parts.isEmpty {
            if let id = fileExtensions[parts.joined(separator: ".")], let url = definitions[id] { return url }
            parts = parts.dropFirst()
        }
        if let languageID, let id = languageIds[languageID], let url = definitions[id] { return url }
        return file.flatMap { definitions[$0] }
    }

    public func icon(forFolder name: String, expanded: Bool) -> URL? {
        let lower = name.lowercased()
        if expanded, let id = folderNamesExpanded[lower], let url = definitions[id] { return url }
        if let id = folderNames[lower], let url = definitions[id] { return url }
        return (expanded ? folderExpanded ?? folder : folder).flatMap { definitions[$0] }
    }
}
