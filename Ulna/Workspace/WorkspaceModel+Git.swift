import AppKit
import UlnaCore

/// A file's diff shown in place of the editor.
struct GitDiffRequest: Equatable, Identifiable {
    let path: String
    let staged: Bool
    var id: String { (staged ? "staged:" : "work:") + path }
}

extension WorkspaceModel {
    // MARK: - Diff view

    func openDiff(_ change: GitChange, staged: Bool) {
        extensionDetail = nil
        extensionHost.activePanelID = nil
        gitDiff = GitDiffRequest(path: change.path, staged: staged)
    }

    func closeDiff() { gitDiff = nil }

    // MARK: - Gutter change markers

    /// Recomputes the change markers of open files. `fetchBase` re-reads the committed text (after a commit,
    /// checkout or any other change git noticed); edits only diff against the text already held.
    func refreshGutters(fetchBase: Bool = true) {
        for document in documents where document.hasEditor || document.id == activeDocumentID {
            updateGutter(for: document, fetchBase: fetchBase, delay: .zero)
        }
    }

    func updateGutter(for document: EditorDocument, fetchBase: Bool, delay: Duration = .milliseconds(300)) {
        gutterTasks[document.id]?.cancel()
        guard git.availability == .ready else {
            if document.hasEditor { document.editor.setChangeRegions([]) }
            return
        }
        let url = document.url
        gutterTasks[document.id] = Task { [weak self, weak document] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let document else { return }
            if fetchBase || self.gutterBase[url] == nil {
                let committed = await self.git.committedText(of: url)
                guard !Task.isCancelled else { return }
                // Not in HEAD: a new file counts as all added; an ignored or outside file gets no markers.
                self.gutterBase[url] = .some(committed ?? (self.git.isNewFile(url) ? "" : nil))
            }
            guard let base = self.gutterBase[url] ?? nil else {
                document.editor.setChangeRegions([])
                return
            }
            let current = document.text
            let regions = await Task.detached(priority: .utility) { LineDiff.regions(old: base, new: current) }.value
            guard !Task.isCancelled else { return }
            document.editor.setChangeRegions(regions)
        }
    }

    /// ⌥F3 / ⇧⌥F3: the next or previous changed block.
    func goToChange(forward: Bool) {
        guard let document = activeDocument else { return }
        document.editor.goToChange(forward: forward)
    }
}
