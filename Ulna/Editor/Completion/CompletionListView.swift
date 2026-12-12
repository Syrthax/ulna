import SwiftUI
import UlnaLSP

/// The suggestion list plus an optional details pane. Hosted in a glass panel.
struct CompletionListView: View {
    @Bindable var model: CompletionModel
    static let rowHeight: CGFloat = 22
    static let visibleRows = 9
    static let detailWidth: CGFloat = 280

    /// Fits the longest visible row: roomy enough for signatures, never a wall.
    private var listWidth: CGFloat { Self.listWidth(for: model) }

    static func listWidth(for model: CompletionModel) -> CGFloat {
        let longest = model.items.prefix(60).map { $0.item.displayLabel.count + min(($0.item.detail ?? "").count, 18) }.max() ?? 10
        return min(max(CGFloat(longest) * 7.4 + 70, 240), 480)
    }

    static func listHeight(for model: CompletionModel) -> CGFloat {
        CGFloat(min(model.items.count, visibleRows)) * rowHeight + 8
    }

    static func showsDetails(for model: CompletionModel) -> Bool {
        guard model.showDetails, let detail = model.selectedDetail else { return false }
        return !(detail.documentation ?? "").isEmpty || (detail.detail ?? "").count > 22
    }

    /// Exact popup size, computed from the same constants the layout uses (no measuring feedback loops).
    static func size(for model: CompletionModel) -> NSSize {
        let listHeight = listHeight(for: model)
        guard showsDetails(for: model) else { return NSSize(width: listWidth(for: model), height: listHeight) }
        return NSSize(width: listWidth(for: model) + 1 + detailWidth, height: max(listHeight, 3 * rowHeight + 8))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            list
            if Self.showsDetails(for: model), let detail = model.selectedDetail {
                Divider().opacity(0.4)
                details(detail)
            }
        }
        .font(.system(size: 12))
        .frame(width: Self.size(for: model).width, height: Self.size(for: model).height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("completion.popup")
    }

    private var listHeight: CGFloat { Self.listHeight(for: model) }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    // Iterate a snapshot (never subscript the live array): the list can shrink mid-update.
                    ForEach(Array(model.items.enumerated()), id: \.offset) { index, ranked in
                        CompletionRow(ranked: ranked, isSelected: index == model.selectedIndex)
                            .frame(height: Self.rowHeight)
                            .id(index)
                            .onTapGesture(count: 2) { model.onAccept?(index) }
                            .onTapGesture { model.selectedIndex = index }
                    }
                }
                .padding(4)
                .id(model.revision)
            }
            .scrollIndicators(.never)
            .onChange(of: model.selectedIndex) { _, index in proxy.scrollTo(index) }
        }
        .frame(width: listWidth, height: listHeight)
    }

    private func details(_ item: CompletionItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                }
                if let documentation = item.documentation, !documentation.isEmpty {
                    Text(MarkdownText.attributed(documentation))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(width: Self.detailWidth, height: max(listHeight, 3 * Self.rowHeight + 8))
        .accessibilityIdentifier("completion.details")
    }
}

private struct CompletionRow: View {
    let ranked: CompletionRanking.Ranked
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 7) {
            CompletionKindIcon(kind: ranked.item.kind, isSelected: isSelected)
            label
                .lineLimit(1)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
            Spacer(minLength: 8)
            if let detail = ranked.item.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 140, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 7).fill(Color.accentColor)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var label: Text {
        let matched = Set(ranked.matches)
        var attributed = AttributedString()
        for (index, character) in ranked.item.displayLabel.enumerated() {
            var piece = AttributedString(String(character))
            if matched.contains(index) {
                piece.foregroundColor = isSelected ? .white : .accentColor
                piece.font = .system(size: 12.5, weight: .bold, design: .monospaced)
            } else {
                piece.font = .system(size: 12.5, design: .monospaced)
            }
            attributed += piece
        }
        return Text(attributed)
    }
}

/// VS Code-like kind glyphs: a coloured symbol per completion kind.
struct CompletionKindIcon: View {
    let kind: CompletionItemKind?
    var isSelected = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isSelected ? Color.white : color)
            .frame(width: 16)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch kind {
        case .method, .function, .constructor: "cube"
        case .field, .property: "wrench"
        case .variable, .value, .reference: "square.stack.3d.down.right"
        case .class, .struct: "square.on.circle"
        case .interface: "circle.grid.cross"
        case .module, .folder, .file: "shippingbox"
        case .enum, .enumMember: "list.bullet"
        case .keyword: "key"
        case .snippet: "text.badge.plus"
        case .constant: "pi"
        case .typeParameter: "t.square"
        case .event: "bolt"
        case .operator: "plus.forwardslash.minus"
        case .color: "paintpalette"
        case .unit: "ruler"
        case .text, .none: "textformat"
        }
    }

    private var color: Color {
        switch kind {
        case .method, .function, .constructor: .purple
        case .field, .property, .variable, .value, .reference: .blue
        case .class, .struct, .interface, .enum, .enumMember, .event: .orange
        case .keyword, .snippet, .operator: .secondary
        case .constant: .teal
        default: .secondary
        }
    }
}

/// Markdown from servers, rendered inline and preserving whitespace. Never throws.
enum MarkdownText {
    static func attributed(_ markdown: String) -> AttributedString {
        let trimmed = String(markdown.prefix(20_000))
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: trimmed, options: options)) ?? AttributedString(trimmed)
    }
}
