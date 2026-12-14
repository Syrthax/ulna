import AppKit
import SwiftUI
import UlnaCore

/// Find in file, living in the window toolbar: the magnifier expands in place into this field. Return = next,
/// ⇧Return or ↑ = previous, ↓ = next, Esc closes. Replace opens from the ⇄ button.
struct FindBar: View {
    @Bindable var workspace: WorkspaceModel
    @FocusState private var focused: Bool
    @State private var showReplace = false
    @AppStorage(ShortcutStore.defaultsKey) private var shortcutsJSON = ""
    private var shortcuts: ShortcutMap { ShortcutMap(json: shortcutsJSON) }

    private var find: FindState { workspace.find }

    var body: some View {
        findRow
            .labelStyle(.iconOnly)
            .buttonStyle(.ulnaIcon(inset: 3))
            .frame(width: 470)
            .onKeyPress(.escape) { close(); return .handled }
            .onAppear {
                focusSoon()
                showReplace = find.isReplaceVisible
            }
            .onChange(of: find.focusToken) { _, _ in focusSoon() }
            .onChange(of: find.isReplaceVisible) { _, visible in showReplace = visible }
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

    /// SwiftUI focus doesn't reach a field inside the toolbar, so find the AppKit text field and focus it directly.
    /// The toolbar item may not be in the window yet, so try a few times.
    private func focusSoon() {
        focused = true
        for delay in [0.0, 0.05, 0.15, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
                      let root = window.contentView?.superview,
                      let field = Self.findField(in: root) else { return }
                if window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }
            }
        }
    }

    private static func findField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable,
           field.accessibilityIdentifier() == "find.field" || field.placeholderString == "Find in file" { return field }
        for child in view.subviews {
            if let found = findField(in: child) { return found }
        }
        return nil
    }

    private var findRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in file", text: $workspace.find.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { workspace.find.step(1, in: editor) }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    workspace.find.step(-1, in: editor)
                    return .handled
                }
                .onKeyPress(.downArrow) { workspace.find.step(1, in: editor); return .handled }
                .onKeyPress(.upArrow) { workspace.find.step(-1, in: editor); return .handled }
                .accessibilityIdentifier("find.field")
            Text(status)
                .font(.caption.monospacedDigit())
                .foregroundStyle((find.matchCount == 0 || find.error != nil) && !find.query.isEmpty ? Color.red : Color.secondary)
                .help(find.error ?? "")
            optionToggle("Aa", isOn: $workspace.find.caseSensitive, help: "Match Case (\(tip(.findToggleCase)))")
            optionToggle("ab", isOn: $workspace.find.wholeWord, help: "Match Whole Word (\(tip(.findToggleWord)))", underline: true)
            optionToggle(".*", isOn: $workspace.find.useRegex, help: "Use Regular Expression (\(tip(.findToggleRegex)))")
            Button("Replace", systemImage: "arrow.left.arrow.right") {
                showReplace.toggle()
                workspace.find.isReplaceVisible = showReplace
            }
            .help("Replace (\(tip(.replace)))")
            .popover(isPresented: $showReplace, arrowEdge: .bottom) { replaceRow.padding(10) }
            Button("Previous Match", systemImage: "chevron.up") { workspace.find.step(-1, in: editor) }
                .help("Previous Match (\(tip(.findPrevious)))")
            Button("Next Match", systemImage: "chevron.down") { workspace.find.step(1, in: editor) }
                .help("Next Match (\(tip(.findNext)))")
            Button("Close", systemImage: "xmark") { close() }
                .help("Close (Esc)")
        }
        .padding(.horizontal, 6)
    }

    private var replaceRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).frame(width: 14)
            TextField(find.useRegex ? "Replace ($1 for groups)" : "Replace", text: $workspace.find.replaceText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .onSubmit { workspace.find.replaceCurrent(in: editor) }
                .accessibilityIdentifier("find.replaceField")
            Button("Replace", systemImage: "arrow.right.square") { workspace.find.replaceCurrent(in: editor) }
                .help("Replace (⏎)")
                .disabled(find.matchCount == 0)
            Button("Replace All", systemImage: "arrow.right.square.fill") { workspace.find.replaceAll(in: editor) }
                .help("Replace All (\(tip(.replaceAll)))")
                .shortcut(.replaceAll, in: shortcuts)
                .disabled(find.matchCount == 0)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.ulnaIcon(inset: 3))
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

    private func tip(_ action: ShortcutAction) -> String { shortcuts.shortcut(for: action)?.display ?? "no shortcut" }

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
