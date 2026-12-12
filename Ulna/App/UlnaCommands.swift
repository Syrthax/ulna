import AppKit
import SwiftUI
import UlnaCore

/// Menu bar. Every action also lives in the command palette.
struct UlnaCommands: Commands {
    @FocusedValue(\.workspace) private var workspace

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { UpdaterModel.shared.checkForUpdates() }
                .disabled(!UpdaterModel.shared.canCheck)
        }
        CommandGroup(after: .newItem) {
            Button("New File…") { workspace?.beginCreate(isFolder: false) }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(workspace?.rootURL == nil)
            Button("New Folder…") { workspace?.beginCreate(isFolder: true) }
                .keyboardShortcut("n", modifiers: [.command, .control])
                .disabled(workspace?.rootURL == nil)
            Divider()
            Button("Open Folder…") { if let workspace { FolderPicker.present(for: workspace) } }
                .keyboardShortcut("o")
                .disabled(workspace == nil)
            Menu("Open Recent") {
                let recents = RecentItems.shared
                ForEach(recents.folders, id: \.self) { url in
                    Button(url.lastPathComponent) { workspace?.openFolder(url) }
                }
                if !recents.files.isEmpty {
                    Divider()
                    ForEach(recents.files, id: \.self) { url in
                        Button("\(url.lastPathComponent) — \(url.deletingLastPathComponent().lastPathComponent)") {
                            workspace?.open(url)
                        }
                    }
                }
                Divider()
                Button("Clear Menu") { recents.clear() }
                    .disabled(recents.folders.isEmpty && recents.files.isEmpty)
            }
            .disabled(workspace == nil)
            Divider()
            Button("Go to File…") { workspace?.palette = .files }
                .keyboardShortcut("p")
                .disabled(workspace?.rootURL == nil)
        }

        CommandGroup(after: .textEditing) {
            Button("Find in File") { workspace?.showFind() }
                .keyboardShortcut("f")
                .disabled(workspace?.activeDocument == nil)
            Button("Find Next") { workspace?.find.step(1, in: workspace?.activeDocument?.editor) }
                .keyboardShortcut("g")
                .disabled(workspace?.find.isVisible != true)
            Button("Find Previous") { workspace?.find.step(-1, in: workspace?.activeDocument?.editor) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(workspace?.find.isVisible != true)
            Button("Replace…") { workspace?.showFind(replace: true) }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(workspace?.activeDocument == nil)
            Button("Toggle Code / Preview") { workspace?.togglePreview() }
                .keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(workspace?.activeDocument?.isPreviewable != true)
            Button("Find in Files") { workspace?.showSearch() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(workspace?.rootURL == nil)
            Button("Replace in Files") { workspace?.showSearch(replace: true) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(workspace?.rootURL == nil)
            Button("Filter Files in Explorer") { workspace?.focusFileSearch() }
                .keyboardShortcut("f", modifiers: [.command, .option, .shift])
                .disabled(workspace?.rootURL == nil)
        }

        CommandMenu("Selection") {
            Button("Add Next Occurrence") { workspace?.activeDocument?.editor.addNextOccurrence() }
                .keyboardShortcut("d")
                .disabled(workspace?.activeDocument == nil)
            Button("Select All Occurrences") { workspace?.activeDocument?.editor.selectAllOccurrences() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Add Cursor Above") { workspace?.activeDocument?.editor.addCursor(lineOffset: -1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(workspace?.activeDocument == nil)
            Button("Add Cursor Below") { workspace?.activeDocument?.editor.addCursor(lineOffset: 1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Go to Matching Bracket") { workspace?.activeDocument?.editor.jumpToMatchingBracket() }
                .keyboardShortcut("\\", modifiers: [.command, .shift])
                .disabled(workspace?.activeDocument == nil)
        }

        CommandMenu("Code") {
            Button("Fold") { workspace?.activeDocument?.editor.foldAtCaret() }
                .keyboardShortcut("[", modifiers: [.command, .option])
                .disabled(workspace?.activeDocument == nil)
            Button("Unfold") { workspace?.activeDocument?.editor.unfoldAtCaret() }
                .keyboardShortcut("]", modifiers: [.command, .option])
                .disabled(workspace?.activeDocument == nil)
            Menu("Changes") {
                Button("Next Change") { workspace?.goToChange(forward: true) }
                    .keyboardShortcut(Self.functionKey(3), modifiers: .option)
                Button("Previous Change") { workspace?.goToChange(forward: false) }
                    .keyboardShortcut(Self.functionKey(3), modifiers: [.option, .shift])
            }
            .disabled(workspace?.activeDocument == nil)
            Menu("Merge Conflicts") {
                Button("Accept Current Change") { resolveConflict(.current) }
                Button("Accept Incoming Change") { resolveConflict(.incoming) }
                Button("Accept Both Changes") { resolveConflict(.both) }
                Divider()
                Button("Accept All Current") { workspace?.activeDocument?.editor.resolveAllConflicts(as: .current) }
                Button("Accept All Incoming") { workspace?.activeDocument?.editor.resolveAllConflicts(as: .incoming) }
                Divider()
                Button("Next Conflict") { workspace?.activeDocument?.editor.goToConflict(forward: true) }
                Button("Previous Conflict") { workspace?.activeDocument?.editor.goToConflict(forward: false) }
            }
            .disabled(workspace?.activeDocument?.editor.conflicts.isEmpty ?? true)
            Divider()
            Button("Fold All") { workspace?.activeDocument?.editor.foldAll() }
                .disabled(workspace?.activeDocument == nil)
            Button("Unfold All") { workspace?.activeDocument?.editor.unfoldAll() }
                .disabled(workspace?.activeDocument == nil)
            Button(Preferences.wordWrap ? "Turn Off Word Wrap" : "Turn On Word Wrap") {
                UserDefaults.standard.set(!Preferences.wordWrap, forKey: Preferences.Key.wordWrap)
            }
            .keyboardShortcut("z", modifiers: .option)
            Divider()
            Button("Rename Symbol…") { workspace?.renameSymbol() }
                .keyboardShortcut(Self.functionKey(2), modifiers: [])
                .disabled(workspace?.activeDocument == nil)
            Button("Quick Fix…") { workspace?.showCodeActions() }
                .keyboardShortcut(.return, modifiers: .option)
                .disabled(workspace?.activeDocument == nil)
            Button("Format Document") { workspace?.formatDocument() }
                .keyboardShortcut("f", modifiers: [.shift, .option])
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Show Signature Help") { workspace?.showSignatureHelp() }
                .keyboardShortcut(" ", modifiers: [.control, .shift])
                .disabled(workspace?.activeDocument == nil)
        }

        CommandGroup(replacing: .saveItem) {
            Button("Close Editor") {
                if let document = workspace?.activeDocument {
                    workspace?.requestClose(document)
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w")
            Button("Save") { workspace?.saveActive() }
                .keyboardShortcut("s")
                .disabled(workspace?.activeDocument == nil)
            Button("Save All") { workspace?.saveAll() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(workspace?.hasUnsavedChanges != true)
            Button("Revert File") { workspace?.activeDocument?.reload() }
                .disabled(workspace?.activeDocument?.isDirty != true)
        }

        CommandMenu("Problems") {
            Button(workspace?.showProblems == true ? "Hide Problems" : "Show Problems") {
                workspace?.showProblems.toggle()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(workspace == nil)
        }

        CommandMenu("Terminal") {
            Button("New Terminal") { workspace?.terminals.newTerminal(in: workspace?.rootURL) }
                .keyboardShortcut("`", modifiers: [.control, .shift])
            Button(workspace?.terminals.isVisible == true ? "Hide Terminal" : "Show Terminal") {
                workspace?.terminals.toggle(in: workspace?.rootURL)
            }
            .keyboardShortcut("`", modifiers: .control)
            Divider()
            Button("Run Selected Text") { workspace?.runSelectedText() }
                .disabled(workspace?.activeDocument == nil)
            Button("Run File") { workspace?.runActiveFile() }
                .keyboardShortcut("r")
                .disabled(workspace?.canRunActiveFile != true)
            Button("Stop Running") { workspace?.runner.stop() }
                .keyboardShortcut(".")
                .disabled(workspace?.runner.phase == .idle || workspace == nil)
            Divider()
            Button("Clear Terminal") { workspace?.terminals.clear() }
                .keyboardShortcut("k")
                .disabled(workspace?.terminals.active == nil)
            Button("Kill Terminal") { workspace?.terminals.kill() }
                .disabled(workspace?.terminals.active == nil)
            Divider()
            Button("Focus Terminal") { workspace?.terminals.focus() }
                .disabled(workspace?.terminals.active == nil)
        }

        CommandMenu("Source Control") {
            Button("Show Explorer") { workspace?.sidebarMode = .files }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(workspace == nil)
            Button("Show Source Control") { workspace?.sidebarMode = .git }
                .keyboardShortcut("g", modifiers: [.control, .shift])
                .disabled(workspace == nil)
            Button("Show Extensions") { workspace?.sidebarMode = .extensions }
                .keyboardShortcut("x", modifiers: [.command, .shift])
                .disabled(workspace == nil)
            Button("Show Run and Debug") { workspace?.sidebarMode = .debug }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(workspace == nil)
            Divider()
            Button("Fetch") { workspace?.git.fetch() }
                .disabled(workspace?.git.availability != .ready)
            Button("Pull") { workspace?.git.pull() }
                .disabled(workspace?.git.availability != .ready || workspace?.git.hasUpstream != true)
            Button("Push") { workspace?.git.push() }
                .disabled(workspace?.git.availability != .ready)
            Divider()
            Button("Open from GitHub…") { workspace?.showRepositories = true }
            Button("Open Repository on GitHub") { workspace?.git.openOnGitHub() }
                .disabled(workspace?.git.repo == nil)
        }

        CommandMenu("Go") {
            Button("Command Palette…") { workspace?.palette = .commands }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Go to Line…") { workspace?.palette = .goToLine }
                .keyboardShortcut("g", modifiers: .control)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Go to Definition") { workspace?.goToDefinition() }
                .keyboardShortcut(Self.functionKey(12), modifiers: [])
                .disabled(workspace?.activeDocument == nil)
            Button("Go to Type Definition") { workspace?.goToTypeDefinition() }
                .disabled(workspace?.activeDocument == nil)
            Button("Go to Implementations") { workspace?.goToImplementation() }
                .keyboardShortcut(Self.functionKey(12), modifiers: .command)
                .disabled(workspace?.activeDocument == nil)
            Button("Find All References") { workspace?.findReferences() }
                .keyboardShortcut(Self.functionKey(12), modifiers: .shift)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Go to Symbol in Editor…") { workspace?.goToSymbolInEditor() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(workspace?.activeDocument == nil)
            Button("Go to Symbol in Workspace…") { workspace?.goToSymbolInWorkspace() }
                .keyboardShortcut("t")
                .disabled(workspace?.rootURL == nil)
            Divider()
            Button("Back") { workspace?.goBack() }
                .keyboardShortcut("-", modifiers: .control)
                .disabled(workspace?.navigationBack.isEmpty != false)
            Button("Forward") { workspace?.goForward() }
                .keyboardShortcut("-", modifiers: [.control, .shift])
                .disabled(workspace?.navigationForward.isEmpty != false)
            Divider()
            Button("Next Editor") { workspace?.selectAdjacentTab(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Button("Previous Editor") { workspace?.selectAdjacentTab(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
        }
    }

    private func resolveConflict(_ resolution: ConflictBlock.Resolution) {
        guard let editor = workspace?.activeDocument?.editor, let block = editor.conflictAtCaret() else { return }
        editor.resolveConflict(block, as: resolution)
    }

    /// F1…F12 as a menu key equivalent.
    private static func functionKey(_ number: Int) -> KeyEquivalent {
        let base = Int(NSF1FunctionKey) + number - 1
        return KeyEquivalent(Character(UnicodeScalar(UInt32(base)) ?? " "))
    }
}
