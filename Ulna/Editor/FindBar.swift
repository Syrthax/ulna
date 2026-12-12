import SwiftUI

/// Floating find-in-file bar at the top of the editor. Return = next, ⇧Return = previous, Esc closes.
struct FindBar: View {
    @Bindable var workspace: WorkspaceModel
    @FocusState private var focused: Bool

    private var find: FindState { workspace.find }

    var body: some View {
        HStack(spacing: 8) {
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
                .foregroundStyle(find.matchCount == 0 && !find.query.isEmpty ? Color.red : Color.secondary)
            Toggle(isOn: $workspace.find.caseSensitive) { Text("Aa").font(.caption.bold()) }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .help("Match Case")
            Button("Previous Match", systemImage: "chevron.up") { workspace.find.step(-1, in: editor) }
                .help("Previous Match (⇧⌘G)")
            Button("Next Match", systemImage: "chevron.down") { workspace.find.step(1, in: editor) }
                .help("Next Match (⌘G)")
            Button("Close", systemImage: "xmark") { close() }
                .help("Close (Esc)")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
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
        .onChange(of: workspace.activeDocumentID) { _, _ in
            // Defer so the new editor is in the window before matches are painted.
            DispatchQueue.main.async { find.search(in: editor, selectFromCaret: false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("find.bar")
    }

    private var editor: EditorController? { workspace.activeDocument?.editor }

    private var status: String {
        if find.query.isEmpty { return "" }
        if find.matchCount == 0 { return "No results" }
        let capped = find.matchCount >= FindState.maxMatches ? "+" : ""
        return "\(find.currentIndex) of \(find.matchCount)\(capped)"
    }

    private func close() {
        workspace.find.hide()
        if let textView = editor?.textView { textView.window?.makeFirstResponder(textView) }
    }
}
