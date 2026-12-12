import SwiftUI
import UlnaCore

/// One palette row.
struct PaletteItem: Identifiable, Sendable {
    enum Kind: Sendable { case file(URL), command(String), line(Int) }
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let shortcut: String
    let matches: [Int]
    let kind: Kind
}

/// VS Code-style palette: files by default, `>` for commands, `:` for go-to-line.
struct CommandPalette: View {
    @Bindable var workspace: WorkspaceModel
    let initialMode: PaletteMode
    @State private var query = ""
    @State private var items: [PaletteItem] = []
    @State private var selected = 0
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: modeSymbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                TextField(prompt, text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .accessibilityIdentifier("palette.field")
                    .onSubmit(runSelected)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            if !items.isEmpty {
                Divider().opacity(0.5)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                PaletteRow(item: item, isSelected: index == selected)
                                    .id(index)
                                    .onTapGesture {
                                        selected = index
                                        runSelected()
                                    }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 380)
                    .onChange(of: selected) { _, value in proxy.scrollTo(value) }
                }
            }
        }
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
        .ulnaGlass(cornerRadius: 18)
        .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
        .onAppear {
            switch initialMode {
            case .files: query = ""
            case .commands: query = ">"
            case .goToLine: query = ":"
            }
            fieldFocused = true
        }
        .task(id: query) { await refresh() }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.escape) { workspace.palette = nil; return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("palette")
    }

    // MARK: - Modes

    private var effectiveMode: PaletteMode {
        if query.hasPrefix(">") { return .commands }
        if query.hasPrefix(":") { return .goToLine }
        return .files
    }

    private var prompt: String {
        switch effectiveMode {
        case .files: "Search files by name (> for commands, : for line)"
        case .commands: "Run a command"
        case .goToLine: "Go to line"
        }
    }

    private var modeSymbol: String {
        switch effectiveMode {
        case .files: "magnifyingglass"
        case .commands: "command"
        case .goToLine: "arrow.right.to.line"
        }
    }

    private func move(_ step: Int) {
        guard !items.isEmpty else { return }
        selected = max(0, min(items.count - 1, selected + step))
    }

    private func refresh() async {
        let mode = effectiveMode
        let text = query
        switch mode {
        case .commands:
            let pattern = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
            let scored: [(Int, PaletteItem)] = PaletteCommands.all(for: workspace).compactMap { command in
                guard let score = FuzzyMatcher.score(pattern: pattern, in: command.title) else { return nil }
                return (score, PaletteItem(
                    id: command.id, title: command.title, detail: "", symbol: command.symbol,
                    shortcut: command.shortcut,
                    matches: FuzzyMatcher.matchedIndices(pattern: pattern, in: command.title),
                    kind: .command(command.id)
                ))
            }
            items = scored.sorted { $0.0 > $1.0 }.map(\.1)
        case .goToLine:
            let digits = text.dropFirst().trimmingCharacters(in: .whitespaces)
            let lineCount = workspace.activeDocument?.editor.lineIndex.lineCount ?? 0
            if let line = Int(digits), line > 0 {
                items = [PaletteItem(
                    id: "line", title: "Go to line \(min(line, max(lineCount, 1)))", detail: "of \(lineCount)",
                    symbol: "arrow.right.to.line", shortcut: "", matches: [], kind: .line(line)
                )]
            } else {
                items = []
            }
        case .files:
            // Debounce, then score off the main thread so big repositories never stall typing.
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let files = workspace.fileIndex
            let root = workspace.rootURL
            let pattern = text.trimmingCharacters(in: .whitespaces)
            let recent = workspace.documents.map(\.url)
            let results = await Task.detached(priority: .userInitiated) {
                Self.scoreFiles(files, root: root, pattern: pattern, recent: recent)
            }.value
            guard !Task.isCancelled else { return }
            items = results
        }
        selected = 0
    }

    nonisolated private static func scoreFiles(
        _ files: [URL], root: URL?, pattern: String, recent: [URL]
    ) -> [PaletteItem] {
        let rootPath = (root?.standardizedFileURL.path ?? "") + "/"
        var scored: [(Int, URL, String)] = []
        scored.reserveCapacity(min(files.count, 2000))
        for url in files {
            if Task.isCancelled { return [] }
            let path = url.standardizedFileURL.path
            let relative = path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : path
            guard var score = FuzzyMatcher.scorePath(pattern: pattern, relativePath: relative) else { continue }
            if pattern.isEmpty, let rank = recent.firstIndex(of: url.standardizedFileURL) { score += 1000 - rank }
            scored.append((score, url, relative))
        }
        scored.sort { $0.0 == $1.0 ? $0.2.count < $1.2.count : $0.0 > $1.0 }
        return scored.prefix(60).map { _, url, relative in
            let name = url.lastPathComponent
            return PaletteItem(
                id: url.path, title: name, detail: (relative as NSString).deletingLastPathComponent,
                symbol: FileIcon.symbol(for: url), shortcut: "",
                matches: FuzzyMatcher.matchedIndices(pattern: pattern, in: name),
                kind: .file(url)
            )
        }
    }

    private func runSelected() {
        guard items.indices.contains(selected) else { return }
        let item = items[selected]
        workspace.palette = nil
        switch item.kind {
        case .file(let url): workspace.open(url)
        case .line(let line): workspace.goToLine(line)
        case .command(let id): PaletteCommands.run(id, in: workspace)
        }
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            highlighted
                .lineLimit(1)
            if !item.detail.isEmpty {
                Text(item.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            if !item.shortcut.isEmpty {
                Text(item.shortcut)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.22))
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    /// Title with matched characters in bold, as VS Code does.
    private var highlighted: Text {
        let matched = Set(item.matches)
        var attributed = AttributedString()
        for (index, character) in item.title.enumerated() {
            var piece = AttributedString(String(character))
            if matched.contains(index) {
                piece.font = .body.weight(.bold)
                piece.foregroundColor = .accentColor
            }
            attributed += piece
        }
        return Text(attributed)
    }
}
