import Foundation
import UlnaCore

/// Inline git blame for the caret's line, fetched after the caret settles.
extension WorkspaceModel {
    func updateBlame() {
        blameTask?.cancel()
        guard let document = activeDocument else { return }
        let editor = document.editor
        guard Preferences.inlineBlame, git.availability == .ready else {
            editor.blameAnnotation = nil
            return
        }
        let line = document.cursor.line
        // Typing on the same line keeps the annotation; moving clears it until the new one arrives.
        if editor.blameAnnotation?.line != line { editor.blameAnnotation = nil }
        blameTask = Task { [weak self, weak document] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, let document else { return }
            let blame = await self.git.blame(document.url, line: line, text: document.text)
            guard !Task.isCancelled, document.cursor.line == line else { return }
            document.editor.blameAnnotation = blame.map { (line, $0.annotation()) }
        }
    }
}

/// Inlay hints for the active file, refreshed after typing pauses (the kerned room moves with the text meanwhile).
extension WorkspaceModel {
    func updateInlayHints() {
        inlayTask?.cancel()
        guard let document = activeDocument, document.language != .plaintext else { return }
        guard Preferences.inlayHints else {
            document.editor.clearInlayHints()
            return
        }
        let version = document.version
        inlayTask = Task { [weak self, weak document] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, let document, let service = self.language else { return }
            let editor = document.editor
            let lines = editor.lineIndex.lineCount
            // Very long files: only around what's on screen.
            let caret = document.cursor.line
            let first = lines > 6000 ? max(caret - 1500, 0) : 0
            let last = lines > 6000 ? min(caret + 1500, lines - 1) : lines - 1
            let hints = await service.inlayHints(document, in: TextSpan(
                start: TextPosition(line: first, character: 0), end: TextPosition(line: last + 1, character: 0)
            ))
            // Positions only match the text they were computed for.
            guard !Task.isCancelled, document.version == version else { return }
            editor.applyInlayHints(hints)
        }
    }
}

/// Code lenses from extensions ("Run test", "3 references"), above their lines.
extension WorkspaceModel {
    func updateCodeLenses() {
        codeLensTask?.cancel()
        guard let document = activeDocument else { return }
        guard Preferences.codeLens else {
            document.editor.applyCodeLenses([])
            return
        }
        let version = document.version
        codeLensTask = Task { [weak self, weak document] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, let document else { return }
            let lenses = await self.extensionHost.codeLenses(for: document)
            guard !Task.isCancelled, document.version == version else { return }
            document.editor.applyCodeLenses(lenses)
        }
    }
}

/// The active file's outline, for breadcrumbs and sticky scroll.
extension WorkspaceModel {
    func updateSymbols() {
        symbolsTask?.cancel()
        guard let document = activeDocument, document.language != .plaintext else { return }
        let first = document.symbols.isEmpty
        symbolsTask = Task { [weak self, weak document] in
            // Quick the first time (the server may still be starting: try again shortly), then after typing pauses.
            for attempt in 0..<(first ? 4 : 1) {
                try? await Task.sleep(for: .milliseconds(first ? 200 + attempt * 600 : 700))
                guard !Task.isCancelled, let self, let document, let service = self.language else { return }
                let symbols = await service.documentSymbols(document)
                guard !Task.isCancelled else { return }
                if symbols != document.symbols { document.symbols = symbols }
                if !symbols.isEmpty { return }
            }
        }
    }
}
