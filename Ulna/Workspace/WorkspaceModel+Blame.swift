import Foundation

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
