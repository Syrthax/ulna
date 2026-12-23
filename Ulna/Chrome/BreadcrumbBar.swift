import SwiftUI
import UlnaCore
import UlnaLSP

/// Where the caret is: folders › file › enclosing symbols. Each symbol opens a menu of its siblings to jump to.
struct BreadcrumbBar: View {
    let workspace: WorkspaceModel
    let document: EditorDocument
    @State private var symbols: [SymbolItem] = []

    var body: some View {
        let path = SymbolParser.path(in: symbols, at: document.cursor)
        ScrollView(.horizontal) {
            HStack(spacing: 3) {
                ForEach(Array(folders.enumerated()), id: \.offset) { _, folder in
                    Text(folder).foregroundStyle(.secondary)
                    chevron
                }
                HStack(spacing: 4) {
                    FileIconView(url: document.url, size: 11)
                    Text(document.name)
                }
                .foregroundStyle(path.isEmpty ? .primary : .secondary)
                ForEach(path) { symbol in
                    chevron
                    Menu {
                        ForEach(siblings(of: symbol)) { sibling in
                            Button { jump(to: sibling) } label: { Label(sibling.name, systemImage: sibling.kind.symbolName) }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: symbol.kind.symbolName).foregroundStyle(.tint)
                            Text(symbol.name).lineLimit(1)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Symbols next to \(symbol.name)")
                }
            }
            .font(.system(size: 11))
            .padding(.horizontal, 14)
        }
        .scrollIndicators(.never)
        .frame(height: 22)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Breadcrumbs")
        .accessibilityIdentifier("breadcrumbs")
        // Symbols are refreshed after typing pauses; the language server may need a moment after opening.
        .task(id: "\(document.id)-\(document.version)") {
            try? await Task.sleep(for: .milliseconds(symbols.isEmpty ? 150 : 700))
            guard !Task.isCancelled, let service = workspace.language else { return }
            let fresh = await service.documentSymbols(document)
            guard !Task.isCancelled else { return }
            symbols = fresh
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.compact.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
    }

    /// Folders between the workspace root and the file (at most the last four).
    private var folders: [String] {
        let parts = workspace.relativePath(document.url).split(separator: "/").map(String.init).dropLast()
        return parts.count > 4 ? ["…"] + parts.suffix(4) : Array(parts)
    }

    private func siblings(of symbol: SymbolItem) -> [SymbolItem] {
        symbols.filter { $0.depth == symbol.depth && $0.container == symbol.container }.prefix(300).map { $0 }
    }

    private func jump(to symbol: SymbolItem) {
        document.editor.goTo(line: symbol.position.line + 1, column: symbol.position.character + 1)
    }
}
