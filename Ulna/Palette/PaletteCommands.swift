import AppKit
import SwiftUI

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
            PaletteCommand(id: "file.openFolder", title: "File: Open Folder…", symbol: "folder", shortcut: "⌘O"),
            PaletteCommand(id: "file.quickOpen", title: "Go to File…", symbol: "magnifyingglass", shortcut: "⌘P"),
            PaletteCommand(id: "go.line", title: "Go to Line…", symbol: "arrow.right.to.line", shortcut: "⌃G"),
            PaletteCommand(id: "lang.workspaceSymbols", title: "Go to Symbol in Workspace…", symbol: "number", shortcut: "⌘T"),
            PaletteCommand(id: "view.toggleSidebar", title: "View: Toggle Sidebar", symbol: "sidebar.left", shortcut: "⌃⌘S"),
            PaletteCommand(id: "workspace.refresh", title: "File: Refresh Explorer", symbol: "arrow.clockwise", shortcut: ""),
            PaletteCommand(id: "view.explorer", title: "View: Show Explorer", symbol: "doc.on.doc", shortcut: "⇧⌘E"),
            PaletteCommand(id: "view.extensions", title: "Extensions: Show Marketplace", symbol: "puzzlepiece.extension", shortcut: "⇧⌘X"),
            PaletteCommand(id: "view.debug", title: "Debug: Show Run and Debug", symbol: "ladybug", shortcut: "⇧⌘D"),
            PaletteCommand(id: "ext.restartHost", title: "Extensions: Restart Extension Host", symbol: "arrow.clockwise", shortcut: ""),
            PaletteCommand(id: "github.open", title: "GitHub: Open Repository from GitHub…", symbol: "arrow.down.circle", shortcut: ""),
            PaletteCommand(id: "ext.format", title: "Format Document (Extension Formatter Only)", symbol: "text.alignleft", shortcut: ""),
            PaletteCommand(id: "ext.showLog", title: "Extensions: Show Extension Host Output", symbol: "text.alignleft", shortcut: ""),
            PaletteCommand(id: "git.show", title: "Git: Show Source Control", symbol: "arrow.triangle.branch", shortcut: "⌃⇧G"),
            PaletteCommand(id: "git.fetch", title: "Git: Fetch", symbol: "arrow.triangle.2.circlepath", shortcut: ""),
            PaletteCommand(id: "git.pull", title: "Git: Pull", symbol: "arrow.down", shortcut: ""),
            PaletteCommand(id: "git.push", title: "Git: Push", symbol: "arrow.up", shortcut: ""),
            PaletteCommand(id: "git.refresh", title: "Git: Refresh", symbol: "arrow.clockwise", shortcut: ""),
            PaletteCommand(id: "git.openGitHub", title: "GitHub: Open Repository in Browser", symbol: "globe", shortcut: ""),
            PaletteCommand(id: "app.settings", title: "Preferences: Open Settings", symbol: "gearshape", shortcut: "⌘,"),
            PaletteCommand(id: "terminal.new", title: "Terminal: Create New Terminal", symbol: "terminal", shortcut: "⌃⇧`"),
            PaletteCommand(id: "terminal.toggle", title: "View: Toggle Terminal", symbol: "rectangle.bottomthird.inset.filled",
                           shortcut: "⌃`"),
        ]
        if workspace.rootURL != nil {
            commands += [
                PaletteCommand(id: "file.newFile", title: "File: New File…", symbol: "doc.badge.plus", shortcut: "⌥⌘N"),
                PaletteCommand(id: "file.newFolder", title: "File: New Folder…", symbol: "folder.badge.plus", shortcut: "⌃⌘N"),
            ]
        }
        if workspace.terminals.active != nil {
            commands += [
                PaletteCommand(id: "terminal.clear", title: "Terminal: Clear", symbol: "clear", shortcut: "⌘K"),
                PaletteCommand(id: "terminal.kill", title: "Terminal: Kill the Active Terminal Instance", symbol: "trash",
                               shortcut: ""),
            ]
        }
        if workspace.activeDocument != nil {
            commands += [
                PaletteCommand(id: "file.save", title: "File: Save", symbol: "square.and.arrow.down", shortcut: "⌘S"),
                PaletteCommand(id: "file.saveAll", title: "File: Save All", symbol: "square.and.arrow.down.on.square",
                               shortcut: "⌥⌘S"),
                PaletteCommand(id: "file.close", title: "View: Close Editor", symbol: "xmark", shortcut: "⌘W"),
                PaletteCommand(id: "file.revert", title: "File: Revert File", symbol: "arrow.uturn.backward", shortcut: ""),
                PaletteCommand(id: "file.reveal", title: "File: Reveal in Finder", symbol: "finder", shortcut: ""),
                PaletteCommand(id: "editor.find", title: "Find in File", symbol: "text.magnifyingglass", shortcut: "⌘F"),
                PaletteCommand(id: "lang.definition", title: "Go to Definition", symbol: "arrow.turn.down.right", shortcut: "F12"),
                PaletteCommand(id: "lang.typeDefinition", title: "Go to Type Definition", symbol: "t.square", shortcut: ""),
                PaletteCommand(id: "lang.implementation", title: "Go to Implementations", symbol: "square.on.square", shortcut: "⌘F12"),
                PaletteCommand(id: "lang.references", title: "Find All References", symbol: "list.bullet.indent", shortcut: "⇧F12"),
                PaletteCommand(id: "lang.rename", title: "Rename Symbol", symbol: "pencil", shortcut: "F2"),
                PaletteCommand(id: "lang.format", title: "Format Document", symbol: "text.alignleft", shortcut: "⇧⌥F"),
                PaletteCommand(id: "lang.codeActions", title: "Quick Fix…", symbol: "lightbulb", shortcut: "⌥⏎"),
                PaletteCommand(id: "lang.signature", title: "Show Signature Help", symbol: "curlybraces", shortcut: "⌃⇧Space"),
                PaletteCommand(id: "lang.symbols", title: "Go to Symbol in Editor…", symbol: "number", shortcut: "⇧⌘O"),
                PaletteCommand(id: "lang.back", title: "Go Back", symbol: "chevron.left", shortcut: "⌃-"),
                PaletteCommand(id: "lang.forward", title: "Go Forward", symbol: "chevron.right", shortcut: "⌃⇧-"),
                PaletteCommand(id: "editor.togglePreview", title: "Toggle Code / Preview (Markdown, SVG)", symbol: "eye", shortcut: "⇧⌘V"),
                PaletteCommand(id: "sidebar.search", title: "Search Files in Sidebar", symbol: "magnifyingglass", shortcut: "⇧⌘F"),
                PaletteCommand(id: "terminal.runSelection", title: "Terminal: Run Selected Text in Active Terminal",
                               symbol: "play.rectangle", shortcut: ""),
                PaletteCommand(id: "terminal.runFile", title: "Run: Run File", symbol: "play.fill", shortcut: "⌘R"),
                PaletteCommand(id: "run.stop", title: "Run: Stop", symbol: "stop.fill", shortcut: "⌘."),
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
        case "ext.restartHost": workspace.extensionHost.restart()
        case "github.open": workspace.showRepositories = true
        case "ext.format": if let document = workspace.activeDocument { Task { await workspace.extensionHost.format(document) } }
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
