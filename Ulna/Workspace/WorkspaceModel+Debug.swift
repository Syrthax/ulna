import Foundation
import UlnaCore
import UlnaLSP

/// Step-through debugging: breakpoints in the gutter, the paused line, and the session's commands.
extension WorkspaceModel {
    func configureDebugger() {
        debug.reveal = { [weak self] url, line in
            self?.reveal(url, at: TextPosition(line: line, character: 0))
        }
        debug.onDecorationsChange = { [weak self] in self?.refreshDebugDecorations() }
    }

    /// Hooks a newly opened document's gutter up to the breakpoints.
    func attachDebugger(to document: EditorDocument) {
        let editor = document.editor
        editor.onCodeLensClick = { [weak self] lens in self?.extensionHost.runCodeLens(lens.id) }
        editor.textView.onFocus = { [weak self, weak document] in
            guard let self, let document else { return }
            self.focusPane(document)
        }
        editor.extensionHover = { [weak self, weak document] position in
            guard let self, let document else { return nil }
            return await self.extensionHost.hover(for: document, at: position)
        }
        editor.extensionCompletions = { [weak self, weak document] position in
            guard let self, let document else { return [] }
            return await self.extensionHost.completions(for: document, at: position)
        }
        editor.onGutterClick = { [weak self, weak document] line in
            guard let self, let document else { return }
            self.debug.toggleBreakpoint(document.url, line: line)
            self.scheduleSessionSave()
        }
        editor.onLinesShifted = { [weak self, weak document] line, removed, added, atStart in
            guard let self, let document else { return }
            self.debug.shift(document.url, editLine: line, removedLines: removed, addedLines: added, atLineStart: atStart)
            self.extensionHost.shiftDecorations(document.url, editLine: line, removedLines: removed, addedLines: added, atLineStart: atStart)
            self.refreshDebugDecorations(document)
        }
        refreshDebugDecorations(document)
    }

    func refreshDebugDecorations() {
        for document in documents { refreshDebugDecorations(document) }
    }

    func refreshDebugDecorations(_ document: EditorDocument) {
        let editor = document.editor
        editor.breakpointLines = debug.breakpointLines(for: document.url)
        editor.unverifiedBreakpoints = debug.unverified[document.url] ?? []
        if let point = debug.executionPoint, point.url == document.url {
            editor.executionLine = point.line
        } else {
            editor.executionLine = nil
        }
    }

    var canDebugActiveFile: Bool {
        activeDocument.map(DebugModel.canDebug) ?? false
    }

    /// F5: start debugging the active file, or continue when paused.
    func startOrContinueDebugging() {
        if debug.state.isStopped {
            debug.continueRunning()
            return
        }
        guard !debug.state.isActive, let document = activeDocument else { return }
        guard DebugModel.canDebug(document) else {
            notice = Notice(
                title: "Can’t Debug “\(document.name)”",
                message: "Ulna can debug \(DebugPlan.supportedNames) files. Use Run (⌘R) for other languages."
            )
            return
        }
        if document.isDirty, !save(document) { return }
        sidebarMode = .debug
        debug.start(document, root: rootURL)
    }

    /// F9: toggles a breakpoint on the caret's line.
    func toggleBreakpointAtCaret() {
        guard let document = activeDocument else { return }
        let editor = document.editor
        let line = editor.lineIndex.line(containing: editor.textView.selectedRange().location)
        debug.toggleBreakpoint(document.url, line: line)
        scheduleSessionSave()
    }
}
