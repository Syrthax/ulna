import SwiftUI
import UlnaCore

/// Coloured file-type icons in the spirit of VS Code's Seti theme: an SF Symbol where a good one exists,
/// otherwise the language's short name as a coloured badge (C, JS, TS, PY…).
enum FileIcon {
    enum Glyph: Equatable {
        case symbol(String)
        case badge(String)
        /// Drawn shapes for logos SF Symbols doesn't have.
        case python
    }

    struct Style: Equatable {
        var glyph: Glyph
        var color: Color
    }

    // Seti palette.
    static let blue = Color(red: 0.32, green: 0.60, blue: 0.73)      // #519ABA
    static let yellow = Color(red: 0.80, green: 0.80, blue: 0.26)    // #CBCB41
    static let orange = Color(red: 0.89, green: 0.47, blue: 0.20)    // #E37933
    static let red = Color(red: 0.80, green: 0.24, blue: 0.27)       // #CC3E44
    static let purple = Color(red: 0.63, green: 0.45, blue: 0.77)    // #A074C4
    static let green = Color(red: 0.55, green: 0.76, blue: 0.26)     // #8DC149
    static let pink = Color(red: 0.96, green: 0.33, blue: 0.52)      // #F55385
    static let gray = Color(red: 0.55, green: 0.58, blue: 0.60)
    static let swiftOrange = Color(red: 0.94, green: 0.32, blue: 0.22)
    static let tsBlue = Color(red: 0.19, green: 0.47, blue: 0.78)

    static func style(for url: URL) -> Style {
        let name = url.lastPathComponent.lowercased()
        if let special = byName[name] { return special }
        if name.hasPrefix(".env") { return Style(glyph: .symbol("gearshape.fill"), color: yellow) }
        if name.hasPrefix("readme") { return Style(glyph: .symbol("info.circle.fill"), color: blue) }
        if name.hasPrefix("license") || name.hasPrefix("licence") { return Style(glyph: .symbol("checkmark.seal.fill"), color: yellow) }
        return byExtension[url.pathExtension.lowercased()] ?? Style(glyph: .symbol("doc"), color: gray)
    }

    /// Plain SF Symbol name (for places that can only show a symbol).
    static func symbol(for url: URL, isDirectory: Bool = false) -> String {
        if isDirectory { return "folder" }
        if case .symbol(let name) = style(for: url).glyph { return name }
        return "doc.text"
    }

    private static let byName: [String: Style] = [
        "package.json": Style(glyph: .symbol("shippingbox.fill"), color: red),
        "package-lock.json": Style(glyph: .symbol("lock.fill"), color: gray),
        "dockerfile": Style(glyph: .symbol("shippingbox.fill"), color: blue),
        "makefile": Style(glyph: .symbol("hammer.fill"), color: orange),
        "cmakelists.txt": Style(glyph: .symbol("hammer.fill"), color: green),
        ".gitignore": Style(glyph: .symbol("arrow.triangle.branch"), color: orange),
        ".gitattributes": Style(glyph: .symbol("arrow.triangle.branch"), color: orange),
        ".gitmodules": Style(glyph: .symbol("arrow.triangle.branch"), color: orange),
        "package.swift": Style(glyph: .symbol("swift"), color: swiftOrange),
        ".swiftlint.yml": Style(glyph: .symbol("checkmark.circle"), color: swiftOrange),
        "tsconfig.json": Style(glyph: .badge("TS"), color: tsBlue),
    ]

    private static let byExtension: [String: Style] = {
        var table: [String: Style] = [:]
        func add(_ extensions: String, _ glyph: Glyph, _ color: Color) {
            for ext in extensions.split(separator: " ") { table[String(ext)] = Style(glyph: glyph, color: color) }
        }
        add("c", .badge("C"), blue)
        add("h", .badge("h"), purple)
        add("cc cpp cxx c++", .badge("C++"), blue)
        add("hh hpp hxx", .badge("h"), purple)
        add("m mm", .badge("M"), blue)
        add("cs", .badge("C#"), purple)
        add("java", .symbol("cup.and.saucer.fill"), red)
        add("class jar", .symbol("cup.and.saucer"), gray)
        add("kt kts", .badge("K"), purple)
        add("swift", .symbol("swift"), swiftOrange)
        add("go", .badge("GO"), blue)
        add("rs", .badge("RS"), orange)
        add("js mjs cjs", .badge("JS"), yellow)
        add("ts mts cts", .badge("TS"), tsBlue)
        add("jsx tsx", .symbol("atom"), blue)
        add("d.ts", .badge("TS"), tsBlue)
        add("vue", .badge("V"), green)
        add("svelte", .badge("S"), orange)
        add("json jsonc json5", .symbol("curlybraces"), yellow)
        add("html htm", .symbol("chevron.left.forwardslash.chevron.right"), orange)
        add("xml plist xib storyboard", .symbol("chevron.left.forwardslash.chevron.right"), green)
        add("css", .symbol("number"), blue)
        add("scss sass", .symbol("number"), pink)
        add("less", .symbol("number"), blue)
        add("md markdown mdx", .badge("M↓"), blue)
        add("py pyi pyw", .python, blue)
        add("ipynb", .symbol("book.closed.fill"), orange)
        add("rb", .symbol("diamond.fill"), red)
        add("php", .badge("php"), purple)
        add("sh bash zsh fish", .symbol("terminal"), green)
        add("yml yaml", .badge("YML"), purple)
        add("toml ini cfg conf", .symbol("gearshape"), gray)
        add("sql db sqlite", .symbol("cylinder.split.1x2"), pink)
        add("lua", .symbol("moon.fill"), blue)
        add("dart", .badge("D"), blue)
        add("txt log", .symbol("text.alignleft"), gray)
        add("pdf", .symbol("doc.richtext.fill"), red)
        add("doc docx rtf pages", .symbol("doc.text.fill"), blue)
        add("xls xlsx csv tsv numbers", .symbol("tablecells"), green)
        add("ppt pptx key", .symbol("rectangle.on.rectangle"), orange)
        add("png jpg jpeg gif webp heic bmp tiff ico icns", .symbol("photo"), purple)
        add("svg", .symbol("scribble"), yellow)
        add("mp4 mov avi mkv webm", .symbol("film"), pink)
        add("mp3 wav aac flac m4a ogg", .symbol("waveform"), pink)
        add("zip tar gz tgz bz2 xz 7z rar", .symbol("archivebox.fill"), orange)
        add("lock", .symbol("lock.fill"), gray)
        add("env", .symbol("gearshape.fill"), yellow)
        add("o a so dylib exe bin wasm", .symbol("cpu"), gray)
        add("ttf otf woff woff2", .symbol("textformat"), red)
        return table
    }()
}

/// Draws a file's icon at sidebar size.
struct FileIconView: View {
    let url: URL
    var size: CGFloat = 16

    var body: some View {
        if let image = themed {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size * 0.95, height: size * 0.95)
                .frame(width: size + 2, height: size)
                .accessibilityHidden(true)
        } else {
            builtIn
        }
    }

    /// From the extension icon theme picked in Settings, if any.
    private var themed: NSImage? {
        let store = ThemeStore.shared
        _ = store.revision
        return store.fileIcon(for: url)
    }

    private var builtIn: some View {
        let style = FileIcon.style(for: url)
        return Group {
            switch style.glyph {
            case .symbol(let name):
                Image(systemName: name)
                    .font(.system(size: size * 0.8, weight: .medium))
            case .badge(let text):
                Text(text)
                    .font(.system(size: badgeSize(text), weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .tracking(-0.3)
            case .python:
                PythonLogo()
                    .frame(width: size * 0.82, height: size * 0.82)
            }
        }
        .foregroundStyle(style.color)
        .frame(width: size + 2, height: size)
        .accessibilityHidden(true)
    }
}

extension FileIconView {
    func badgeSize(_ text: String) -> CGFloat {
        switch text.count {
        case 1: size * 0.9
        case 2: size * 0.68
        default: size * 0.5
        }
    }
}

/// Two interlocking snakes, blue and yellow, simplified so it reads at 12–16 pt.
struct PythonLogo: View {
    static let blue = Color(red: 0.216, green: 0.463, blue: 0.671)    // #3776AB
    static let yellow = Color(red: 1.0, green: 0.831, blue: 0.231)    // #FFD43B

    var body: some View {
        ZStack {
            snake(Self.blue)
            snake(Self.yellow).rotationEffect(.degrees(180))
        }
        .accessibilityHidden(true)
    }

    private func snake(_ color: Color) -> some View {
        ZStack {
            Snake().fill(color)
            Eye().fill(.white.opacity(0.95))
        }
    }

    private struct Eye: Shape {
        func path(in rect: CGRect) -> Path {
            Path(ellipseIn: CGRect(
                x: rect.minX + 0.34 * rect.width, y: rect.minY + 0.08 * rect.height,
                width: 0.08 * rect.width, height: 0.08 * rect.height
            ))
        }
    }

    /// One snake in a unit square: head at the top, a band across, and a body down the left.
    /// The other snake is the same shape turned 180°, which leaves a small gap between the two.
    private struct Snake: Shape {
        func path(in rect: CGRect) -> Path {
            let width = rect.width, height = rect.height
            func box(_ left: CGFloat, _ top: CGFloat, _ boxWidth: CGFloat, _ boxHeight: CGFloat) -> CGRect {
                CGRect(x: rect.minX + left * width, y: rect.minY + top * height, width: boxWidth * width, height: boxHeight * height)
            }
            let radius = CGSize(width: width * 0.1, height: height * 0.1)
            var path = Path()
            path.addRoundedRect(in: box(0.27, 0.02, 0.45, 0.32), cornerSize: radius)   // head
            path.addRoundedRect(in: box(0.02, 0.26, 0.68, 0.24), cornerSize: radius)   // band
            path.addRoundedRect(in: box(0.02, 0.26, 0.24, 0.46), cornerSize: radius)   // body
            return path
        }
    }
}

/// Sidebar folder icon: tinted, open when expanded.
struct FolderIconView: View {
    let isExpanded: Bool
    var size: CGFloat = 16
    /// White on the selection pill, which is itself the accent colour.
    var isSelected = false

    /// The folder's name, for icon themes with per-folder icons (src, tests, node_modules…).
    var name: String?

    var body: some View {
        let store = ThemeStore.shared
        let _ = store.revision
        if let image = store.folderIcon(named: name ?? "", expanded: isExpanded) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size * 0.95, height: size * 0.95)
                .frame(width: size + 2, height: size)
                .accessibilityHidden(true)
        } else {
            builtIn
        }
    }

    private var builtIn: some View {
        Image(systemName: isExpanded ? "folder.fill" : "folder")
            .font(.system(size: size * 0.8, weight: .medium))
            .foregroundStyle(isSelected ? Color.white : Color.accentColor)
            .frame(width: size + 2, height: size)
            .accessibilityHidden(true)
    }
}
