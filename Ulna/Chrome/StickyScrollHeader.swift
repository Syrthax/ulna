import SwiftUI
import UlnaCore
import UlnaLSP

/// The first lines of the class and function you're scrolled into, pinned to the top of the editor. Click one to go
/// to it. Built from the language server's outline, so it appears once a server answers for the file.
struct StickyScrollHeader: View {
    let document: EditorDocument

    var body: some View {
        let rows = self.rows
        if !rows.isEmpty {
            let editor = document.editor
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows, id: \.id) { row in
                    Button { editor.goTo(line: row.line + 1) } label: {
                        HStack(spacing: 0) {
                            Text("\(row.line + 1)")
                                .font(Font(NSFont.monospacedDigitSystemFont(ofSize: max(editor.theme.font.pointSize - 1, 9), weight: .regular)))
                                .foregroundStyle(Color(editor.theme.lineNumber))
                                .frame(width: max(editor.ruler.ruleThickness - 20, 0), alignment: .trailing)
                                .padding(.trailing, 20 + editor.textView.textContainerInset.width + 5)
                            Text(row.text)
                                .font(Font(editor.theme.font))
                                .foregroundStyle(Color(editor.theme.foreground))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(height: lineHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Go to line \(row.line + 1)")
                }
            }
            .background(Color(editor.theme.background))
            .overlay(alignment: .bottom) { Divider() }
            .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sticky scroll")
        }
    }

    private struct Row: Identifiable { let id: Int; let line: Int; let text: String }

    private var lineHeight: CGFloat {
        let font = document.editor.theme.font
        return ceil(font.ascender - font.descender + font.leading) + 2
    }

    private var rows: [Row] {
        guard document.viewMode == .code, !document.symbols.isEmpty else { return [] }
        let top = document.firstVisibleLine
        // The header covers lines itself: settle on the rows for the line just below it.
        let first = SymbolParser.sticky(in: document.symbols, topLine: top)
        let symbols = SymbolParser.sticky(in: document.symbols, topLine: top + first.count)
        let editor = document.editor
        let index = editor.lineIndex
        let text = editor.text as NSString
        return symbols.compactMap { symbol in
            guard let line = symbol.range?.start.line, line < index.lineCount else { return nil }
            let range = index.contentRange(ofLine: line)
            guard NSMaxRange(range) <= text.length else { return nil }
            let content = text.substring(with: range).replacingOccurrences(of: "\t", with: String(repeating: " ", count: Preferences.tabSize))
            return Row(id: symbol.id, line: line, text: String(content.prefix(300)))
        }
    }
}
