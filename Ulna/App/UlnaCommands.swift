import AppKit
import SwiftUI
import UlnaCore

/// Menu bar. Every action also lives in the command palette.
struct UlnaCommands: Commands {
    @FocusedValue(\.workspace) private var workspace
    /// Re-reading the stored JSON here makes every menu pick up a shortcut changed in Settings right away.
    @AppStorage(ShortcutStore.defaultsKey) private var shortcutsJSON = ""
    private var shortcuts: ShortcutMap { ShortcutMap(json: shortcutsJSON) }
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Kept for opens that come from outside any view (Spotlight results, Handoff).
        let _ = { StartupLauncher.opener = openWindow }()
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { UpdaterModel.shared.checkForUpdates() }
                .disabled(!UpdaterModel.shared.canCheck)
        }
        CommandGroup(before: .windowList) {
            Button("Welcome to Ulna") { openWindow(id: "startup") }
                .keyboardShortcut("1", modifiers: [.command, .shift])
            Divider()
        }
        CommandGroup(after: .newItem) {
            Button("New File…") { workspace?.beginCreate(isFolder: false) }
                .shortcut(.newFile, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
            Button("New Folder…") { workspace?.beginCreate(isFolder: true) }
                .shortcut(.newFolder, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
            Divider()
            Button("Open Folder…") { if let workspace { FolderPicker.present(for: workspace) } }
                .shortcut(.openFolder, in: shortcuts)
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
                .shortcut(.goToFile, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
        }

        CommandGroup(after: .textEditing) {
            Button("Find in File") { workspace?.showFind() }
                .shortcut(.findInFile, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Find Next") { workspace?.find.step(1, in: workspace?.activeDocument?.editor) }
                .shortcut(.findNext, in: shortcuts)
                .disabled(workspace?.find.isVisible != true)
            Button("Find Previous") { workspace?.find.step(-1, in: workspace?.activeDocument?.editor) }
                .shortcut(.findPrevious, in: shortcuts)
                .disabled(workspace?.find.isVisible != true)
            Button("Match Case") { workspace?.find.caseSensitive.toggle() }
                .shortcut(.findToggleCase, in: shortcuts)
                .disabled(workspace?.find.isVisible != true)
            Button("Match Whole Word") { workspace?.find.wholeWord.toggle() }
                .shortcut(.findToggleWord, in: shortcuts)
                .disabled(workspace?.find.isVisible != true)
            Button("Use Regular Expression") { workspace?.find.useRegex.toggle() }
                .shortcut(.findToggleRegex, in: shortcuts)
                .disabled(workspace?.find.isVisible != true)
            Button("Replace…") { workspace?.showFind(replace: true) }
                .shortcut(.replace, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Toggle Code / Preview") { workspace?.togglePreview() }
                .shortcut(.toggleCodePreview, in: shortcuts)
                .disabled(workspace?.activeDocument?.isPreviewable != true)
            Button("Find in Files") { workspace?.showSearch() }
                .shortcut(.findInFiles, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
            Button("Replace in Files") { workspace?.showSearch(replace: true) }
                .shortcut(.replaceInFiles, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
            Button("Filter Files in Explorer") { workspace?.focusFileSearch() }
                .shortcut(.filterExplorer, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
        }

        CommandMenu("Selection") {
            Button("Add Next Occurrence") { workspace?.activeDocument?.editor.addNextOccurrence() }
                .shortcut(.addNextOccurrence, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Select All Occurrences") { workspace?.activeDocument?.editor.selectAllOccurrences() }
                .shortcut(.selectAllOccurrences, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Add Cursor Above") { workspace?.activeDocument?.editor.addCursor(lineOffset: -1) }
                .shortcut(.addCursorAbove, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Add Cursor Below") { workspace?.activeDocument?.editor.addCursor(lineOffset: 1) }
                .shortcut(.addCursorBelow, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Go to Matching Bracket") { workspace?.activeDocument?.editor.jumpToMatchingBracket() }
                .shortcut(.matchingBracket, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
        }

        CommandMenu("Code") {
            Button("Fold") { workspace?.activeDocument?.editor.foldAtCaret() }
                .shortcut(.fold, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Unfold") { workspace?.activeDocument?.editor.unfoldAtCaret() }
                .shortcut(.unfold, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Menu("Changes") {
                Button("Next Change") { workspace?.goToChange(forward: true) }
                    .shortcut(.nextChange, in: shortcuts)
                Button("Previous Change") { workspace?.goToChange(forward: false) }
                    .shortcut(.previousChange, in: shortcuts)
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
                .shortcut(.foldAll, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Unfold All") { workspace?.activeDocument?.editor.unfoldAll() }
                .shortcut(.unfoldAll, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button(Preferences.wordWrap ? "Turn Off Word Wrap" : "Turn On Word Wrap") {
                UserDefaults.standard.set(!Preferences.wordWrap, forKey: Preferences.Key.wordWrap)
            }
            .shortcut(.wordWrap, in: shortcuts)
            Divider()
            Button("Rename Symbol…") { workspace?.renameSymbol() }
                .shortcut(.renameSymbol, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Quick Fix…") { workspace?.showCodeActions() }
                .shortcut(.quickFix, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Fix Errors with AI") { if let workspace { Task { await IDEBridge.shared.fixActiveErrors(in: workspace) } } }
                .shortcut(.fixWithAI, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Format Document") { workspace?.formatDocument() }
                .shortcut(.formatDocument, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Show Signature Help") { workspace?.showSignatureHelp() }
                .shortcut(.signatureHelp, in: shortcuts)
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
                .shortcut(.closeEditor, in: shortcuts)
            Button("Save") { workspace?.saveActive() }
                .shortcut(.save, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Save All") { workspace?.saveAll() }
                .shortcut(.saveAll, in: shortcuts)
                .disabled(workspace?.hasUnsavedChanges != true)
            Button("Revert File") { workspace?.activeDocument?.reload() }
                .shortcut(.revertFile, in: shortcuts)
                .disabled(workspace?.activeDocument?.isDirty != true)
        }

        CommandMenu("Problems") {
            Button(workspace?.showProblems == true ? "Hide Problems" : "Show Problems") {
                workspace?.showProblems.toggle()
            }
            .shortcut(.toggleProblems, in: shortcuts)
            .disabled(workspace == nil)
        }

        CommandMenu("Terminal") {
            Button("New Terminal") { workspace?.terminals.newTerminal(in: workspace?.rootURL) }
                .shortcut(.newTerminal, in: shortcuts)
            Button(workspace?.terminals.isVisible == true ? "Hide Terminal" : "Show Terminal") {
                workspace?.terminals.toggle(in: workspace?.rootURL)
            }
            .shortcut(.toggleTerminal, in: shortcuts)
            Divider()
            Button("Run Selected Text") { workspace?.runSelectedText() }
                .shortcut(.runSelectedText, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Run File") { workspace?.runActiveFile() }
                .shortcut(.runFile, in: shortcuts)
                .disabled(workspace?.canRunActiveFile != true)
            Button("Run Task…") { workspace?.showTasks() }
                .shortcut(.runTask, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
            Button("Run Build Task") { workspace?.runBuildTask() }
                .shortcut(.runBuildTask, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
            Button("Stop Running") { workspace?.runner.stop() }
                .shortcut(.stopRunning, in: shortcuts)
                .disabled(workspace?.runner.phase == .idle || workspace == nil)
            Divider()
            Button("Clear Terminal") { workspace?.terminals.clear() }
                .shortcut(.clearTerminal, in: shortcuts)
                .disabled(workspace?.terminals.active == nil)
            Button("Kill Terminal") { workspace?.terminals.kill() }
                .disabled(workspace?.terminals.active == nil)
            Divider()
            Button("Focus Terminal") { workspace?.terminals.focus() }
                .disabled(workspace?.terminals.active == nil)
        }

        CommandMenu("Debug") {
            let debug = workspace?.debug
            Button(debug?.state.isStopped == true ? "Continue" : "Start Debugging") { workspace?.startOrContinueDebugging() }
                .shortcut(.startDebugging, in: shortcuts)
                .disabled(workspace == nil || (debug?.state.isActive == true && debug?.state.isStopped != true)
                          || (debug?.state.isActive != true && workspace?.canDebugActiveFile != true))
            Button("Pause") { debug?.pause() }
                .shortcut(.pauseDebugging, in: shortcuts)
                .disabled(debug?.state != .running)
            Button("Stop Debugging") { debug?.stop() }
                .shortcut(.stopDebugging, in: shortcuts)
                .disabled(debug?.state.isActive != true)
            Button("Restart Debugging") { debug?.restart() }
                .shortcut(.restartDebugging, in: shortcuts)
                .disabled(debug?.state.isActive != true)
            Divider()
            Button("Step Over") { debug?.stepOver() }
                .shortcut(.stepOver, in: shortcuts)
                .disabled(debug?.state.isStopped != true)
            Button("Step Into") { debug?.stepInto() }
                .shortcut(.stepInto, in: shortcuts)
                .disabled(debug?.state.isStopped != true)
            Button("Step Out") { debug?.stepOut() }
                .shortcut(.stepOut, in: shortcuts)
                .disabled(debug?.state.isStopped != true)
            Divider()
            Button("Toggle Breakpoint") { workspace?.toggleBreakpointAtCaret() }
                .shortcut(.toggleBreakpoint, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Remove All Breakpoints") { debug?.removeAllBreakpoints(); workspace?.scheduleSessionSave() }
                .disabled(debug?.breakpoints.isEmpty != false)
        }

        CommandMenu("Source Control") {
            Button("Show Explorer") { workspace?.sidebarMode = .files }
                .shortcut(.showExplorer, in: shortcuts)
                .disabled(workspace == nil)
            Button("Show Source Control") { workspace?.sidebarMode = .git }
                .shortcut(.showSourceControl, in: shortcuts)
                .disabled(workspace == nil)
            Button("Show Extensions") { workspace?.sidebarMode = .extensions }
                .shortcut(.showExtensions, in: shortcuts)
                .disabled(workspace == nil)
            Button("Show Run and Debug") { workspace?.sidebarMode = .debug }
                .shortcut(.showDebug, in: shortcuts)
                .disabled(workspace == nil)
            Button(workspace?.isSplit == true ? "Join Editors" : "Split Editor") { workspace?.toggleSplit() }
                .shortcut(.splitEditor, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Fetch") { workspace?.git.fetch() }
                .shortcut(.gitFetch, in: shortcuts)
                .disabled(workspace?.git.availability != .ready)
            Button("Pull") { workspace?.git.pull() }
                .shortcut(.gitPull, in: shortcuts)
                .disabled(workspace?.git.availability != .ready || workspace?.git.hasUpstream != true)
            Button("Push") { workspace?.git.push() }
                .shortcut(.gitPush, in: shortcuts)
                .disabled(workspace?.git.availability != .ready)
            Divider()
            Button("Open from GitHub…") { workspace?.showRepositories = true }
            Button("Open Repository on GitHub") { workspace?.git.openOnGitHub() }
                .disabled(workspace?.git.repo == nil)
        }

        CommandMenu("Go") {
            Button("Command Palette…") { workspace?.palette = .commands }
                .shortcut(.commandPalette, in: shortcuts)
            Button("Go to Line…") { workspace?.palette = .goToLine }
                .shortcut(.goToLine, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Go to Definition") { workspace?.goToDefinition() }
                .shortcut(.goToDefinition, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Go to Type Definition") { workspace?.goToTypeDefinition() }
                .shortcut(.goToTypeDefinition, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Go to Implementations") { workspace?.goToImplementation() }
                .shortcut(.goToImplementation, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Find All References") { workspace?.findReferences() }
                .shortcut(.findReferences, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Divider()
            Button("Go to Symbol in Editor…") { workspace?.goToSymbolInEditor() }
                .shortcut(.symbolInEditor, in: shortcuts)
                .disabled(workspace?.activeDocument == nil)
            Button("Go to Symbol in Workspace…") { workspace?.goToSymbolInWorkspace() }
                .shortcut(.symbolInWorkspace, in: shortcuts)
                .disabled(workspace?.rootURL == nil)
            Divider()
            Button("Back") { workspace?.goBack() }
                .shortcut(.navigateBack, in: shortcuts)
                .disabled(workspace?.navigationBack.isEmpty != false)
            Button("Forward") { workspace?.goForward() }
                .shortcut(.navigateForward, in: shortcuts)
                .disabled(workspace?.navigationForward.isEmpty != false)
            Divider()
            Button("Next Editor") { workspace?.selectAdjacentTab(1) }
                .shortcut(.nextEditor, in: shortcuts)
            Button("Previous Editor") { workspace?.selectAdjacentTab(-1) }
                .shortcut(.previousEditor, in: shortcuts)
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
