import SwiftUI

/// Floating find-in-file bar at the top of the editor. Return = next, ⇧Return = previous, Esc closes.
struct FindBar: View {
    @Bindable var workspace: WorkspaceModel
    @FocusState private var focused: Bool

    private var find: FindState { workspace.find }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            findRow
            if find.isReplaceVisible { replaceRow }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.ulnaIcon(inset: 3))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .ulnaGlass(cornerRadius: 12)
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .padding(10)
        .onKeyPress(.escape) { close(); return .handled }
        .onAppear { focused = true }
        .onChange(of: find.focusToken) { _, _ in focused = true }
        .onChange(of: find.query) { _, _ in find.search(in: editor) }
        .onChange(of: find.caseSensitive) { _, _ in find.search(in: editor) }
        .onChange(of: find.wholeWord) { _, _ in find.search(in: editor) }
        .onChange(of: find.useRegex) { _, _ in find.search(in: editor) }
        .onChange(of: workspace.activeDocumentID) { _, _ in
            // Defer so the new editor is in the window before matches are painted.
            DispatchQueue.main.async { find.search(in: editor, selectFromCaret: false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("find.bar")
    }

    private var findRow: some View {
        HStack(spacing: 8) {
            Button(find.isReplaceVisible ? "Hide Replace" : "Show Replace",
                   systemImage: find.isReplaceVisible ? "chevron.down" : "chevron.right") {
                workspace.find.isReplaceVisible.toggle()
            }
            .help("Toggle Replace (⌥⌘F)")
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in file", text: $workspace.find.query)
                .textFieldStyle(.plain)
                .frame(minWidth: 160)
                .focused($focused)
                .onSubmit { workspace.find.step(1, in: editor) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    workspace.find.step(-1, in: editor)
                    return .handled
                }
                .accessibilityIdentifier("find.field")
            Text(status)
                .font(.caption.monospacedDigit())
                .foregroundStyle((find.matchCount == 0 || find.error != nil) && !find.query.isEmpty ? Color.red : Color.secondary)
                .help(find.error ?? "")
            optionToggle("Aa", isOn: $workspace.find.caseSensitive, help: "Match Case")
            optionToggle("ab", isOn: $workspace.find.wholeWord, help: "Match Whole Word", underline: true)
            optionToggle(".*", isOn: $workspace.find.useRegex, help: "Use Regular Expression")
            Button("Previous Match", systemImage: "chevron.up") { workspace.find.step(-1, in: editor) }
                .help("Previous Match (⇧⌘G)")
            Button("Next Match", systemImage: "chevron.down") { workspace.find.step(1, in: editor) }
                .help("Next Match (⌘G)")
            Button("Close", systemImage: "xmark") { close() }
                .help("Close (Esc)")
        }
    }

    private var replaceRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).frame(width: 14)
            TextField(find.useRegex ? "Replace ($1 for groups)" : "Replace", text: $workspace.find.replaceText)
                .textFieldStyle(.plain)
                .frame(minWidth: 160)
                .onSubmit { workspace.find.replaceCurrent(in: editor) }
                .accessibilityIdentifier("find.replaceField")
            Button("Replace", systemImage: "arrow.right.square") { workspace.find.replaceCurrent(in: editor) }
                .help("Replace (⏎)")
                .disabled(find.matchCount == 0)
            Button("Replace All", systemImage: "arrow.right.square.fill") { workspace.find.replaceAll(in: editor) }
                .help("Replace All (⌥⌘⏎)")
                .keyboardShortcut(.return, modifiers: [.option, .command])
                .disabled(find.matchCount == 0)
        }
    }

    private func optionToggle(_ title: String, isOn: Binding<Bool>, help: String, underline: Bool = false) -> some View {
        Toggle(isOn: isOn) {
            Text(title).font(.system(size: 11, weight: .bold, design: .monospaced)).underline(underline)
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .ulnaHoverHighlight()
        .help(help)
    }

    private var editor: EditorController? { workspace.activeDocument?.editor }

    private var status: String {
        if find.query.isEmpty { return "" }
        if find.error != nil { return "Invalid regex" }
        if find.matchCount == 0 { return "No results" }
        let capped = find.matchCount >= FindState.maxMatches ? "+" : ""
        return "\(find.currentIndex) of \(find.matchCount)\(capped)"
    }

    private func close() {
        workspace.find.hide()
        if let textView = editor?.textView { textView.window?.makeFirstResponder(textView) }
    }
}
