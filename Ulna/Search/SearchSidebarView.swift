import SwiftUI
import UlnaCore

/// The Search sidebar: query, options, replace, and results grouped by file. ⇧⌘F focuses it, ⇧⌘H opens replace.
struct SearchSidebarView: View {
    @Bindable var workspace: WorkspaceModel
    @Bindable var model: ProjectSearchModel
    @FocusState private var queryFocused: Bool
    @State private var confirmReplaceAll = false

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider().opacity(0.4)
            if workspace.rootURL == nil {
                ContentUnavailableView("No Folder", systemImage: "folder", description: Text("Open a folder to search it."))
            } else {
                results
            }
        }
        .onChange(of: model.focusToken) { _, _ in queryFocused = true }
        .onAppear { queryFocused = true }
        .onChange(of: model.query) { _, _ in model.scheduleSearch(in: workspace) }
        .onChange(of: model.caseSensitive) { _, _ in model.scheduleSearch(in: workspace) }
        .onChange(of: model.wholeWord) { _, _ in model.scheduleSearch(in: workspace) }
        .onChange(of: model.useRegex) { _, _ in model.scheduleSearch(in: workspace) }
        .onChange(of: model.include) { _, _ in model.scheduleSearch(in: workspace) }
        .onChange(of: model.exclude) { _, _ in model.scheduleSearch(in: workspace) }
        .confirmationDialog(
            "Replace \(model.matchCount) occurrence\(model.matchCount == 1 ? "" : "s") in \(model.results.count) file\(model.results.count == 1 ? "" : "s")?",
            isPresented: $confirmReplaceAll, titleVisibility: .visible
        ) {
            Button("Replace All", role: .destructive) { model.replace(model.results, in: workspace) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Open files change in their editors (undo with ⌘Z). Other files are rewritten on disk right away.")
        }
        .accessibilityIdentifier("search.sidebar")
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button(model.showReplace ? "Hide Replace" : "Show Replace", systemImage: model.showReplace ? "chevron.down" : "chevron.right") {
                    model.showReplace.toggle()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.ulnaIcon(inset: 3))
                .help("Toggle Replace (⇧⌘H)")
                field("Search", text: $model.query, focus: true) {
                    toggle("Aa", $model.caseSensitive, "Match Case")
                    toggle("ab", $model.wholeWord, "Match Whole Word", underline: true)
                    toggle(".*", $model.useRegex, "Use Regular Expression")
                }
            }
            if model.showReplace {
                HStack(spacing: 6) {
                    Color.clear.frame(width: 18, height: 1)
                    field(model.useRegex ? "Replace ($1 for groups)" : "Replace", text: $model.replacement) {
                        Button("Replace All", systemImage: "arrow.right.square.fill") { confirmReplaceAll = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.ulnaIcon(inset: 3))
                            .disabled(model.results.isEmpty)
                            .help("Replace All")
                    }
                }
            }
            if model.showFilters {
                field("Files to include (*.swift, src/**)", text: $model.include) {}
                field("Files to exclude (build/, *.min.js)", text: $model.exclude) {}
            }
            HStack {
                Button(model.showFilters ? "Hide Filters" : "Show Filters", systemImage: "ellipsis") { model.showFilters.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.ulnaIcon(inset: 3))
                    .help("Include / exclude files")
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(model.error != nil ? Color.red : Color.secondary)
                    .lineLimit(2)
                Spacer()
                if model.isSearching { ProgressView().controlSize(.small) }
            }
            .padding(.leading, 2)
        }
        .padding(10)
    }

    private func field<Trailing: View>(
        _ prompt: String, text: Binding<String>, focus: Bool = false, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 4) {
            if focus {
                TextField(prompt, text: text)
                    .textFieldStyle(.plain)
                    .focused($queryFocused)
                    .onSubmit { model.search(in: workspace) }
                    .accessibilityIdentifier("search.field")
            } else {
                TextField(prompt, text: text)
                    .textFieldStyle(.plain)
                    .onSubmit { model.search(in: workspace) }
            }
            trailing()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
    }

    private func toggle(_ title: String, _ isOn: Binding<Bool>, _ help: String, underline: Bool = false) -> some View {
        Toggle(isOn: isOn) {
            Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).underline(underline)
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .ulnaHoverHighlight()
        .help(help)
    }

    private var summary: String {
        if let error = model.error { return error }
        if let status = model.status { return status }
        if model.query.isEmpty { return "" }
        if model.results.isEmpty { return model.isSearching ? "Searching…" : "No results" }
        let files = model.results.count
        let more = model.truncated ? "+" : ""
        return "\(model.matchCount)\(more) result\(model.matchCount == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s")"
    }

    // MARK: - Results

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.results) { file in
                    fileHeader(file)
                    if !model.collapsed.contains(file.url) {
                        ForEach(file.matches) { match in
                            matchRow(match, in: file)
                        }
                    }
                }
            }
            .padding(.bottom, 12)
        }
    }

    private func fileHeader(_ file: SearchFileResult) -> some View {
        let collapsed = model.collapsed.contains(file.url)
        return HStack(spacing: 6) {
            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 10)
            FileIconView(url: file.url, size: 14)
            Text(file.url.lastPathComponent).font(.callout.weight(.medium)).lineLimit(1)
            Text((workspace.relativePath(file.url) as NSString).deletingLastPathComponent)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: 4)
            if model.showReplace {
                Button("Replace in File", systemImage: "arrow.right.square") { model.replace([file], in: workspace) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.ulnaIcon(inset: 2))
                    .help("Replace in This File")
            }
            Button("Dismiss", systemImage: "xmark") { model.dismiss(file) }
                .labelStyle(.iconOnly)
                .buttonStyle(.ulnaIcon(inset: 2))
                .help("Dismiss")
            Text("\(file.matches.count)")
                .font(.caption2.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary, in: .capsule)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .ulnaHoverHighlight(cornerRadius: 5)
        .contentShape(.rect)
        .onTapGesture {
            if collapsed { model.collapsed.remove(file.url) } else { model.collapsed.insert(file.url) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(file.url.lastPathComponent), \(file.matches.count) matches, \(collapsed ? "collapsed" : "expanded")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: collapsed ? "Expand" : "Collapse") {
            if collapsed { model.collapsed.remove(file.url) } else { model.collapsed.insert(file.url) }
        }
    }

    private func matchRow(_ match: SearchMatch, in file: SearchFileResult) -> some View {
        HStack(spacing: 6) {
            Text(highlighted(match))
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1)
            Spacer(minLength: 4)
            if model.showReplace {
                Button("Replace", systemImage: "arrow.right.square") {
                    model.replace([SearchFileResult(url: file.url, matches: [match])], in: workspace)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.ulnaIcon(inset: 2))
                .help("Replace")
            }
            Button("Dismiss", systemImage: "xmark") { model.dismiss(file, match: match) }
                .labelStyle(.iconOnly)
                .buttonStyle(.ulnaIcon(inset: 2))
                .help("Dismiss")
            Text("\(match.line + 1)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.leading, 34)
        .padding(.trailing, 10)
        .padding(.vertical, 3)
        .ulnaHoverHighlight(cornerRadius: 4)
        .contentShape(.rect)
        .onTapGesture { workspace.reveal(match, in: file.url) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Line \(match.line + 1): \(match.preview.trimmingCharacters(in: .whitespaces))")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Open Match") { workspace.reveal(match, in: file.url) }
    }

    /// The preview line with the matched text marked.
    private func highlighted(_ match: SearchMatch) -> AttributedString {
        var text = AttributedString(match.preview)
        text.foregroundColor = .secondary
        if match.previewRange.length > 0, let range = Range(match.previewRange, in: match.preview),
           let marked = Range(range, in: text) {
            text[marked].foregroundColor = .primary
            text[marked].backgroundColor = .yellow.opacity(0.35)
            text[marked].font = .system(size: 12, weight: .semibold, design: .monospaced)
        }
        return text
    }
}
