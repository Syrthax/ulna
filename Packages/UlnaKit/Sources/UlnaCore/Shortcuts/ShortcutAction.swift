import Foundation

/// Every command that can have a keyboard shortcut, with its default.
public enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    // File
    case newFile, newFolder, openFolder, goToFile, closeEditor, save, saveAll, revertFile
    // Find
    case findInFile, findNext, findPrevious, replace, replaceAll, findToggleCase, findToggleWord, findToggleRegex
    case toggleCodePreview, findInFiles, replaceInFiles, filterExplorer
    // Selection
    case addNextOccurrence, selectAllOccurrences, addCursorAbove, addCursorBelow, matchingBracket
    // Code
    case fold, unfold, foldAll, unfoldAll, nextChange, previousChange, wordWrap, renameSymbol, quickFix, fixWithAI, formatDocument, signatureHelp
    // Views
    case toggleProblems, showExplorer, showSourceControl, showExtensions, showDebug, splitEditor
    // Terminal & Run
    case newTerminal, toggleTerminal, runFile, runSelectedText, stopRunning, clearTerminal, runTask, runBuildTask
    // Debug
    case startDebugging, stopDebugging, restartDebugging, toggleBreakpoint, stepOver, stepInto, stepOut, pauseDebugging
    // Git
    case gitFetch, gitPull, gitPush
    // Go
    case commandPalette, goToLine, goToDefinition, goToTypeDefinition, goToImplementation, findReferences
    case symbolInEditor, symbolInWorkspace, navigateBack, navigateForward, nextEditor, previousEditor

    public var id: String { rawValue }

    public enum Group: String, CaseIterable, Sendable {
        case file = "File", find = "Find", selection = "Selection", code = "Code", views = "Views"
        case terminal = "Terminal & Run", debug = "Debug", git = "Git", go = "Go"
    }

    public var group: Group {
        switch self {
        case .newFile, .newFolder, .openFolder, .goToFile, .closeEditor, .save, .saveAll, .revertFile: .file
        case .findInFile, .findNext, .findPrevious, .replace, .replaceAll, .findToggleCase, .findToggleWord, .findToggleRegex,
             .toggleCodePreview, .findInFiles, .replaceInFiles, .filterExplorer: .find
        case .addNextOccurrence, .selectAllOccurrences, .addCursorAbove, .addCursorBelow, .matchingBracket: .selection
        case .fold, .unfold, .foldAll, .unfoldAll, .nextChange, .previousChange, .wordWrap, .renameSymbol, .quickFix, .fixWithAI,
             .formatDocument, .signatureHelp: .code
        case .toggleProblems, .showExplorer, .showSourceControl, .showExtensions, .showDebug, .splitEditor: .views
        case .newTerminal, .toggleTerminal, .runFile, .runSelectedText, .stopRunning, .clearTerminal, .runTask, .runBuildTask: .terminal
        case .startDebugging, .stopDebugging, .restartDebugging, .toggleBreakpoint, .stepOver, .stepInto, .stepOut, .pauseDebugging: .debug
        case .gitFetch, .gitPull, .gitPush: .git
        case .commandPalette, .goToLine, .goToDefinition, .goToTypeDefinition, .goToImplementation, .findReferences,
             .symbolInEditor, .symbolInWorkspace, .navigateBack, .navigateForward, .nextEditor, .previousEditor: .go
        }
    }

    public var title: String {
        switch self {
        case .newFile: "New File…"
        case .newFolder: "New Folder…"
        case .openFolder: "Open Folder…"
        case .goToFile: "Go to File…"
        case .closeEditor: "Close Editor"
        case .save: "Save"
        case .saveAll: "Save All"
        case .revertFile: "Revert File"
        case .findInFile: "Find in File"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .replace: "Replace…"
        case .replaceAll: "Replace All"
        case .findToggleCase: "Match Case"
        case .findToggleWord: "Match Whole Word"
        case .findToggleRegex: "Use Regular Expression"
        case .toggleCodePreview: "Toggle Code / Preview"
        case .findInFiles: "Find in Files"
        case .replaceInFiles: "Replace in Files"
        case .filterExplorer: "Filter Files in Explorer"
        case .addNextOccurrence: "Add Next Occurrence"
        case .selectAllOccurrences: "Select All Occurrences"
        case .addCursorAbove: "Add Cursor Above"
        case .addCursorBelow: "Add Cursor Below"
        case .matchingBracket: "Go to Matching Bracket"
        case .fold: "Fold"
        case .unfold: "Unfold"
        case .foldAll: "Fold All"
        case .unfoldAll: "Unfold All"
        case .nextChange: "Next Change"
        case .previousChange: "Previous Change"
        case .wordWrap: "Toggle Word Wrap"
        case .renameSymbol: "Rename Symbol…"
        case .quickFix: "Quick Fix…"
        case .fixWithAI: "Fix Errors with AI"
        case .formatDocument: "Format Document"
        case .signatureHelp: "Show Signature Help"
        case .toggleProblems: "Show / Hide Problems"
        case .showExplorer: "Show Explorer"
        case .showSourceControl: "Show Source Control"
        case .showExtensions: "Show Extensions"
        case .showDebug: "Show Run and Debug"
        case .splitEditor: "Split Editor"
        case .newTerminal: "New Terminal"
        case .toggleTerminal: "Show / Hide Terminal"
        case .runFile: "Run File"
        case .runSelectedText: "Run Selected Text"
        case .stopRunning: "Stop Running"
        case .clearTerminal: "Clear Terminal"
        case .runTask: "Run Task…"
        case .runBuildTask: "Run Build Task"
        case .startDebugging: "Start Debugging / Continue"
        case .stopDebugging: "Stop Debugging"
        case .restartDebugging: "Restart Debugging"
        case .toggleBreakpoint: "Toggle Breakpoint"
        case .stepOver: "Step Over"
        case .stepInto: "Step Into"
        case .stepOut: "Step Out"
        case .pauseDebugging: "Pause"
        case .gitFetch: "Fetch"
        case .gitPull: "Pull"
        case .gitPush: "Push"
        case .commandPalette: "Command Palette…"
        case .goToLine: "Go to Line…"
        case .goToDefinition: "Go to Definition"
        case .goToTypeDefinition: "Go to Type Definition"
        case .goToImplementation: "Go to Implementations"
        case .findReferences: "Find All References"
        case .symbolInEditor: "Go to Symbol in Editor…"
        case .symbolInWorkspace: "Go to Symbol in Workspace…"
        case .navigateBack: "Back"
        case .navigateForward: "Forward"
        case .nextEditor: "Next Editor"
        case .previousEditor: "Previous Editor"
        }
    }

    public var defaultShortcut: KeyShortcut? {
        let cmd = KeyShortcut.Modifiers.command, shf = KeyShortcut.Modifiers.shift, opt = KeyShortcut.Modifiers.option, ctl = KeyShortcut.Modifiers.control
        switch self {
        case .newFile: return KeyShortcut("n", [cmd, opt])
        case .newFolder: return KeyShortcut("n", [cmd, ctl])
        case .openFolder: return KeyShortcut("o", cmd)
        case .goToFile: return KeyShortcut("p", cmd)
        case .closeEditor: return KeyShortcut("w", cmd)
        case .save: return KeyShortcut("s", cmd)
        case .saveAll: return KeyShortcut("s", [cmd, opt])
        case .findInFile: return KeyShortcut("f", cmd)
        case .findNext: return KeyShortcut("g", cmd)
        case .findPrevious: return KeyShortcut("g", [cmd, shf])
        case .replace: return KeyShortcut("f", [cmd, opt])
        case .replaceAll: return KeyShortcut("return", [cmd, opt])
        case .findToggleCase: return KeyShortcut("c", [cmd, opt])
        case .findToggleWord: return KeyShortcut("b", [cmd, opt])
        case .findToggleRegex: return KeyShortcut("r", [cmd, opt])
        case .toggleCodePreview: return KeyShortcut("v", [cmd, shf])
        case .findInFiles: return KeyShortcut("f", [cmd, shf])
        case .replaceInFiles: return KeyShortcut("h", [cmd, shf])
        case .filterExplorer: return KeyShortcut("f", [cmd, opt, shf])
        case .addNextOccurrence: return KeyShortcut("d", cmd)
        case .selectAllOccurrences: return KeyShortcut("l", [cmd, shf])
        case .addCursorAbove: return KeyShortcut("up", [cmd, opt])
        case .addCursorBelow: return KeyShortcut("down", [cmd, opt])
        case .matchingBracket: return KeyShortcut("\\", [cmd, shf])
        case .fold: return KeyShortcut("[", [cmd, opt])
        case .unfold: return KeyShortcut("]", [cmd, opt])
        case .nextChange: return KeyShortcut("f3", opt)
        case .previousChange: return KeyShortcut("f3", [opt, shf])
        case .wordWrap: return KeyShortcut("z", opt)
        case .renameSymbol: return KeyShortcut("f2")
        case .quickFix: return KeyShortcut("return", opt)
        case .fixWithAI: return KeyShortcut("e", [cmd, opt])
        case .formatDocument: return KeyShortcut("f", [shf, opt])
        case .signatureHelp: return KeyShortcut("space", [ctl, shf])
        case .toggleProblems: return KeyShortcut("m", [cmd, shf])
        case .showExplorer: return KeyShortcut("e", [cmd, shf])
        case .showSourceControl: return KeyShortcut("g", [ctl, shf])
        case .showExtensions: return KeyShortcut("x", [cmd, shf])
        case .showDebug: return KeyShortcut("d", [cmd, shf])
        case .splitEditor: return KeyShortcut("\\", cmd)
        case .newTerminal: return KeyShortcut("`", [ctl, shf])
        case .toggleTerminal: return KeyShortcut("`", ctl)
        case .runFile: return KeyShortcut("r", cmd)
        case .stopRunning: return KeyShortcut(".", cmd)
        case .clearTerminal: return KeyShortcut("k", [cmd, opt])
        case .runBuildTask: return KeyShortcut("b", [cmd, shf])
        case .startDebugging: return KeyShortcut("f5")
        case .stopDebugging: return KeyShortcut("f5", shf)
        case .restartDebugging: return KeyShortcut("f5", [cmd, shf])
        case .toggleBreakpoint: return KeyShortcut("f9")
        case .stepOver: return KeyShortcut("f10")
        case .stepInto: return KeyShortcut("f11")
        case .stepOut: return KeyShortcut("f11", shf)
        case .pauseDebugging: return KeyShortcut("f6")
        case .commandPalette: return KeyShortcut("k", cmd)
        case .goToLine: return KeyShortcut("g", ctl)
        case .goToDefinition: return KeyShortcut("f12")
        case .goToImplementation: return KeyShortcut("f12", cmd)
        case .findReferences: return KeyShortcut("f12", shf)
        case .symbolInEditor: return KeyShortcut("o", [cmd, shf])
        case .symbolInWorkspace: return KeyShortcut("t", cmd)
        case .navigateBack: return KeyShortcut("-", ctl)
        case .navigateForward: return KeyShortcut("-", [ctl, shf])
        case .nextEditor: return KeyShortcut("]", [cmd, shf])
        case .previousEditor: return KeyShortcut("[", [cmd, shf])
        case .revertFile, .foldAll, .unfoldAll, .runSelectedText, .runTask, .gitFetch, .gitPull, .gitPush, .goToTypeDefinition: return nil
        }
    }
}
