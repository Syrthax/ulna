import AppKit
import SwiftUI
import UlnaCore

/// Commands shown in the palette (`>`). The menu bar exposes the same actions.
struct PaletteCommand {
    let id: String
    let title: String
    let symbol: String
    let shortcut: String
}

@MainActor
enum PaletteCommands {
    static func all(for workspace: WorkspaceModel) -> [PaletteCommand] {
        var commands = [
            PaletteCommand(id: "file.openFolder", title: "File: Open Folder…", symbol: "folder", shortcut: ShortcutStore.display(.openFolder)),
            PaletteCommand(id: "file.quickOpen", title: "Go to File…", symbol: "magnifyingglass", shortcut: ShortcutStore.display(.goToFile)),
            PaletteCommand(id: "go.line", title: "Go to Line…", symbol: "arrow.right.to.line", shortcut: ShortcutStore.display(.goToLine)),
            PaletteCommand(id: "lang.workspaceSymbols", title: "Go to Symbol in Workspace…", symbol: "number", shortcut: ShortcutStore.display(.symbolInWorkspace)),
            PaletteCommand(id: "view.toggleSidebar", title: "View: Toggle Sidebar", symbol: "sidebar.left", shortcut: "⌃⌘S"),
            PaletteCommand(id: "workspace.refresh", title: "File: Refresh Explorer", symbol: "arrow.clockwise", shortcut: ""),
            PaletteCommand(id: "view.explorer", title: "View: Show Explorer", symbol: "doc.on.doc", shortcut: ShortcutStore.display(.showExplorer)),
            PaletteCommand(id: "view.extensions", title: "Extensions: Show Marketplace", symbol: "puzzlepiece.extension", shortcut: ShortcutStore.display(.showExtensions)),
            PaletteCommand(id: "view.debug", title: "Debug: Show Run and Debug", symbol: "ladybug", shortcut: ShortcutStore.display(.showDebug)),
            PaletteCommand(id: "view.testing", title: "Testing: Show Tests", symbol: "testtube.2", shortcut: ""),
            PaletteCommand(id: "test.runAll", title: "Testing: Run All Tests", symbol: "play.diamond", shortcut: ""),
            PaletteCommand(id: "tasks.run", title: "Tasks: Run Task…", symbol: "play.rectangle", shortcut: ShortcutStore.display(.runTask)),
            PaletteCommand(id: "tasks.build", title: "Tasks: Run Build Task", symbol: "hammer", shortcut: ShortcutStore.display(.runBuildTask)),
            PaletteCommand(id: "file.history", title: "File: Local History…", symbol: "clock.arrow.circlepath", shortcut: ""),
            PaletteCommand(id: "view.split", title: "View: Split Editor / Join Editors", symbol: "rectangle.split.2x1", shortcut: ShortcutStore.display(.splitEditor)),
            PaletteCommand(id: "debug.start", title: "Debug: Start Debugging / Continue", symbol: "ladybug.fill", shortcut: ShortcutStore.display(.startDebugging)),
            PaletteCommand(id: "debug.stop", title: "Debug: Stop Debugging", symbol: "stop.fill", shortcut: ShortcutStore.display(.stopDebugging)),
            PaletteCommand(id: "debug.toggleBreakpoint", title: "Debug: Toggle Breakpoint", symbol: "circle.fill", shortcut: ShortcutStore.display(.toggleBreakpoint)),
            PaletteCommand(id: "debug.removeBreakpoints", title: "Debug: Remove All Breakpoints", symbol: "trash", shortcut: ""),
            PaletteCommand(id: "ext.restartHost", title: "Extensions: Restart Extension Host", symbol: "arrow.clockwise", shortcut: ""),
            PaletteCommand(id: "github.open", title: "GitHub: Open Repository from GitHub…", symbol: "arrow.down.circle", shortcut: ""),
            PaletteCommand(id: "ext.format", title: "Format Document (Extension Formatter Only)", symbol: "text.alignleft", shortcut: ""),
            PaletteCommand(id: "ext.showLog", title: "Extensions: Show Extension Host Output", symbol: "text.alignleft", shortcut: ""),
            PaletteCommand(id: "git.show", title: "Git: Show Source Control", symbol: "arrow.triangle.branch", shortcut: ShortcutStore.display(.showSourceControl)),
            PaletteCommand(id: "git.fetch", title: "Git: Fetch", symbol: "arrow.triangle.2.circlepath", shortcut: ""),
            PaletteCommand(id: "git.pull", title: "Git: Pull", symbol: "arrow.down", shortcut: ""),
            PaletteCommand(id: "git.push", title: "Git: Push", symbol: "arrow.up", shortcut: ""),
            PaletteCommand(id: "git.refresh", title: "Git: Refresh", symbol: "arrow.clockwise", shortcut: ""),
            PaletteCommand(id: "git.openGitHub", title: "GitHub: Open Repository in Browser", symbol: "globe", shortcut: ""),
            PaletteCommand(id: "app.settings", title: "Preferences: Open Settings", symbol: "gearshape", shortcut: "⌘,"),
            PaletteCommand(id: "app.colorTheme", title: "Preferences: Color Theme…", symbol: "paintpalette", shortcut: ""),
            PaletteCommand(id: "app.iconTheme", title: "Preferences: File Icon Theme…", symbol: "photo.on.rectangle", shortcut: ""),
            PaletteCommand(id: "problems.toggle", title: "View: Toggle Problems", symbol: "exclamationmark.triangle", shortcut: ShortcutStore.display(.toggleProblems)),
            PaletteCommand(id: "terminal.new", title: "Terminal: Create New Terminal", symbol: "terminal", shortcut: ShortcutStore.display(.newTerminal)),
            PaletteCommand(id: "terminal.toggle", title: "View: Toggle Terminal", symbol: "rectangle.bottomthird.inset.filled",
                           shortcut: ShortcutStore.display(.toggleTerminal)),
        ]
        if workspace.rootURL != nil {
            commands += [
                PaletteCommand(id: "file.newFile", title: "File: New File…", symbol: "doc.badge.plus", shortcut: ShortcutStore.display(.newFile)),
                PaletteCommand(id: "file.newFolder", title: "File: New Folder…", symbol: "folder.badge.plus", shortcut: ShortcutStore.display(.newFolder)),
            ]
        }
        if workspace.terminals.active != nil {
            commands += [
                PaletteCommand(id: "terminal.clear", title: "Terminal: Clear", symbol: "clear", shortcut: ShortcutStore.display(.clearTerminal)),
                PaletteCommand(id: "terminal.kill", title: "Terminal: Kill the Active Terminal Instance", symbol: "trash",
                               shortcut: ""),
            ]
        }
        if workspace.activeDocument != nil {
            commands += [
                PaletteCommand(id: "file.save", title: "File: Save", symbol: "square.and.arrow.down", shortcut: ShortcutStore.display(.save)),
                PaletteCommand(id: "file.saveAll", title: "File: Save All", symbol: "square.and.arrow.down.on.square",
                               shortcut: ShortcutStore.display(.saveAll)),
                PaletteCommand(id: "file.close", title: "View: Close Editor", symbol: "xmark", shortcut: ShortcutStore.display(.closeEditor)),
                PaletteCommand(id: "file.revert", title: "File: Revert File", symbol: "arrow.uturn.backward", shortcut: ""),
                PaletteCommand(id: "file.reveal", title: "File: Reveal in Finder", symbol: "finder", shortcut: ""),
                PaletteCommand(id: "editor.find", title: "Find in File", symbol: "text.magnifyingglass", shortcut: ShortcutStore.display(.findInFile)),
                PaletteCommand(id: "find.replace", title: "Replace in File", symbol: "arrow.left.arrow.right", shortcut: ShortcutStore.display(.replace)),
                PaletteCommand(id: "search.find", title: "Search: Find in Files", symbol: "magnifyingglass", shortcut: ShortcutStore.display(.findInFiles)),
                PaletteCommand(id: "search.replace", title: "Search: Replace in Files", symbol: "arrow.left.arrow.right", shortcut: ShortcutStore.display(.replaceInFiles)),
                PaletteCommand(id: "sel.nextOccurrence", title: "Selection: Add Next Occurrence", symbol: "plus.rectangle.on.rectangle", shortcut: ShortcutStore.display(.addNextOccurrence)),
                PaletteCommand(id: "sel.allOccurrences", title: "Selection: Select All Occurrences",
                               symbol: "text.line.first.and.arrowtriangle.forward", shortcut: ShortcutStore.display(.selectAllOccurrences)),
                PaletteCommand(id: "sel.cursorAbove", title: "Selection: Add Cursor Above", symbol: "arrow.up.to.line", shortcut: ShortcutStore.display(.addCursorAbove)),
                PaletteCommand(id: "sel.cursorBelow", title: "Selection: Add Cursor Below", symbol: "arrow.down.to.line", shortcut: ShortcutStore.display(.addCursorBelow)),
                PaletteCommand(id: "sel.bracket", title: "Go to Matching Bracket", symbol: "curlybraces", shortcut: ShortcutStore.display(.matchingBracket)),
                PaletteCommand(id: "fold.fold", title: "Fold", symbol: "chevron.right", shortcut: ShortcutStore.display(.fold)),
                PaletteCommand(id: "fold.unfold", title: "Unfold", symbol: "chevron.down", shortcut: ShortcutStore.display(.unfold)),
                PaletteCommand(id: "fold.all", title: "Fold All", symbol: "chevron.right.2", shortcut: ""),
                PaletteCommand(id: "fold.unfoldAll", title: "Unfold All", symbol: "chevron.down.2", shortcut: ""),
                PaletteCommand(id: "view.wordWrap", title: "View: Toggle Word Wrap", symbol: "text.word.spacing", shortcut: ShortcutStore.display(.wordWrap)),
                PaletteCommand(id: "lang.definition", title: "Go to Definition", symbol: "arrow.turn.down.right", shortcut: ShortcutStore.display(.goToDefinition)),
                PaletteCommand(id: "lang.typeDefinition", title: "Go to Type Definition", symbol: "t.square", shortcut: ""),
                PaletteCommand(id: "lang.implementation", title: "Go to Implementations", symbol: "square.on.square", shortcut: ShortcutStore.display(.goToImplementation)),
                PaletteCommand(id: "lang.references", title: "Find All References", symbol: "list.bullet.indent", shortcut: ShortcutStore.display(.findReferences)),
                PaletteCommand(id: "lang.rename", title: "Rename Symbol", symbol: "pencil", shortcut: ShortcutStore.display(.renameSymbol)),
                PaletteCommand(id: "lang.format", title: "Format Document", symbol: "text.alignleft", shortcut: ShortcutStore.display(.formatDocument)),
                PaletteCommand(id: "lang.codeActions", title: "Quick Fix…", symbol: "lightbulb", shortcut: ShortcutStore.display(.quickFix)),
                PaletteCommand(id: "lang.fixAI", title: "Fix Errors with AI", symbol: "sparkles", shortcut: ShortcutStore.display(.fixWithAI)),
                PaletteCommand(id: "lang.signature", title: "Show Signature Help", symbol: "curlybraces", shortcut: ShortcutStore.display(.signatureHelp)),
                PaletteCommand(id: "lang.symbols", title: "Go to Symbol in Editor…", symbol: "number", shortcut: ShortcutStore.display(.symbolInEditor)),
                PaletteCommand(id: "lang.back", title: "Go Back", symbol: "chevron.left", shortcut: ShortcutStore.display(.navigateBack)),
                PaletteCommand(id: "lang.forward", title: "Go Forward", symbol: "chevron.right", shortcut: ShortcutStore.display(.navigateForward)),
                PaletteCommand(id: "editor.togglePreview", title: "Toggle Code / Preview (Markdown, SVG)", symbol: "eye", shortcut: ShortcutStore.display(.toggleCodePreview)),
                PaletteCommand(id: "sidebar.search", title: "Filter Files in Explorer", symbol: "line.3.horizontal.decrease", shortcut: ShortcutStore.display(.filterExplorer)),
                PaletteCommand(id: "terminal.runSelection", title: "Terminal: Run Selected Text in Active Terminal",
                               symbol: "play.rectangle", shortcut: ""),
                PaletteCommand(id: "terminal.runFile", title: "Run: Run File", symbol: "play.fill", shortcut: ShortcutStore.display(.runFile)),
                PaletteCommand(id: "run.stop", title: "Run: Stop", symbol: "stop.fill", shortcut: ShortcutStore.display(.stopRunning)),
            ]
        }
        for item in workspace.extensionHost.commands {
            let title = item.category.map { "\($0): \(item.title)" } ?? item.title
            commands.append(PaletteCommand(id: "ext:" + item.command, title: title, symbol: "puzzlepiece.extension", shortcut: ""))
        }
        return commands
    }

    static func run(_ id: String, in workspace: WorkspaceModel) {
        if id.hasPrefix("ext:") { workspace.extensionHost.run(String(id.dropFirst(4))); return }
        switch id {
        case "file.openFolder": FolderPicker.present(for: workspace)
        case "file.quickOpen": workspace.palette = .files
        case "go.line": workspace.palette = .goToLine
        case "view.toggleSidebar":
            NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
        case "view.explorer": workspace.sidebarMode = .files
        case "view.extensions": workspace.sidebarMode = .extensions
        case "view.debug": workspace.sidebarMode = .debug
        case "view.testing": workspace.sidebarMode = .testing
        case "test.runAll":
            workspace.sidebarMode = .testing
            workspace.testing.setRoot(workspace.rootURL)
            workspace.testing.runAll()
        case "view.split": workspace.toggleSplit()
        case "file.history": workspace.showLocalHistory()
        case "tasks.run": workspace.showTasks()
        case "tasks.build": workspace.runBuildTask()
        case "debug.start": workspace.startOrContinueDebugging()
        case "debug.stop": workspace.debug.stop()
        case "debug.toggleBreakpoint": workspace.toggleBreakpointAtCaret()
        case "debug.removeBreakpoints": workspace.debug.removeAllBreakpoints()
        case "ext.restartHost": workspace.extensionHost.restart()
        case "github.open": workspace.showRepositories = true
        case "app.colorTheme": workspace.pickTheme(.color)
        case "app.iconTheme": workspace.pickTheme(.icon)
        case "ext.format": if let document = workspace.activeDocument { Task { await workspace.extensionHost.format(document) } }
        case "problems.toggle": workspace.showProblems.toggle()
        case "find.replace": workspace.showFind(replace: true)
        case "search.find": workspace.showSearch()
        case "search.replace": workspace.showSearch(replace: true)
        case "sel.nextOccurrence": workspace.activeDocument?.editor.addNextOccurrence()
        case "sel.allOccurrences": workspace.activeDocument?.editor.selectAllOccurrences()
        case "sel.cursorAbove": workspace.activeDocument?.editor.addCursor(lineOffset: -1)
        case "sel.cursorBelow": workspace.activeDocument?.editor.addCursor(lineOffset: 1)
        case "sel.bracket": workspace.activeDocument?.editor.jumpToMatchingBracket()
        case "fold.fold": workspace.activeDocument?.editor.foldAtCaret()
        case "fold.unfold": workspace.activeDocument?.editor.unfoldAtCaret()
        case "fold.all": workspace.activeDocument?.editor.foldAll()
        case "fold.unfoldAll": workspace.activeDocument?.editor.unfoldAll()
        case "view.wordWrap": UserDefaults.standard.set(!Preferences.wordWrap, forKey: Preferences.Key.wordWrap)
        case "lang.fixAI": Task { await IDEBridge.shared.fixActiveErrors(in: workspace) }
        case "lang.definition": workspace.goToDefinition()
        case "lang.typeDefinition": workspace.goToTypeDefinition()
        case "lang.implementation": workspace.goToImplementation()
        case "lang.references": workspace.findReferences()
        case "lang.rename": workspace.renameSymbol()
        case "lang.format": workspace.formatDocument()
        case "lang.codeActions": workspace.showCodeActions()
        case "lang.signature": workspace.showSignatureHelp()
        case "lang.symbols": workspace.goToSymbolInEditor()
        case "lang.workspaceSymbols": workspace.goToSymbolInWorkspace()
        case "lang.back": workspace.goBack()
        case "lang.forward": workspace.goForward()
        case "ext.showLog": if let file = workspace.extensionHost.exportLog() { workspace.open(file) }
        case "git.show": workspace.sidebarMode = .git
        case "git.fetch": workspace.git.fetch()
        case "git.pull": workspace.git.pull()
        case "git.push": workspace.git.push()
        case "git.refresh": Task { await workspace.git.refresh(includeGitHub: true) }
        case "git.openGitHub": workspace.git.openOnGitHub()
        case "workspace.refresh": workspace.refreshTree()
        case "app.settings": NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        case "file.save": workspace.saveActive()
        case "file.saveAll": workspace.saveAll()
        case "file.close": if let doc = workspace.activeDocument { workspace.requestClose(doc) }
        case "file.revert": workspace.activeDocument?.reload()
        case "file.reveal":
            if let url = workspace.activeDocument?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case "editor.find":
            workspace.showFind()
        case "editor.togglePreview": workspace.togglePreview()
        case "sidebar.search": workspace.focusFileSearch()
        case "terminal.new": workspace.terminals.newTerminal(in: workspace.rootURL)
        case "terminal.toggle": workspace.terminals.toggle(in: workspace.rootURL)
        case "terminal.clear": workspace.terminals.clear()
        case "terminal.kill": workspace.terminals.kill()
        case "terminal.runSelection": workspace.runSelectedText()
        case "terminal.runFile": workspace.runActiveFile()
        case "run.stop": workspace.runner.stop()
        case "file.newFile": workspace.beginCreate(isFolder: false)
        case "file.newFolder": workspace.beginCreate(isFolder: true)
        default: break
        }
    }
}

/// Folder chooser. Non-modal so a stuck panel can never block the app.
@MainActor
enum FolderPicker {
    static func present(for workspace: WorkspaceModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder to open in Ulna"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { workspace.openFolder(url) }
        }
    }
}
