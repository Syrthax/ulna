import Foundation

/// Two editors side by side. Each open file has one editor (its own undo and scroll), so the panes always show two
/// different files: the active one, where typing and commands go, and `splitOtherID` in the other pane.
extension WorkspaceModel {
    var isSplit: Bool { splitOtherID != nil }

    /// The files shown left and right while split.
    var splitPanes: (left: EditorDocument, right: EditorDocument)? {
        guard let other = documents.first(where: { $0.id == splitOtherID }), let active = activeDocument, active.id != other.id
        else { return nil }
        return splitActiveOnRight ? (other, active) : (active, other)
    }

    /// ⌘\: the active file moves to a pane on the right, the previous tab stays on the left. Again: back to one pane.
    func toggleSplit() {
        if isSplit {
            splitOtherID = nil
            return
        }
        guard let active = activeDocument else { return }
        guard let index = documents.firstIndex(where: { $0.id == active.id }), documents.count > 1 else {
            notice = Notice(title: "Open Another File to Split",
                            message: "Each side of the split shows a different file. Open a second file, then split the editor.")
            return
        }
        let neighbour = index > 0 ? documents[index - 1] : documents[index + 1]
        splitOtherID = neighbour.id
        splitActiveOnRight = true
    }

    /// "Open to the Side" on a tab: show `document` next to the active file.
    func openToSide(_ document: EditorDocument) {
        guard let active = activeDocument, active.id != document.id else { return toggleSplit() }
        splitOtherID = active.id
        splitActiveOnRight = true
        activeDocumentID = document.id
    }

    /// The user clicked into a pane's editor: it becomes the active one.
    func focusPane(_ document: EditorDocument) {
        guard isSplit, document.id != activeDocumentID else { return }
        activeDocumentID = document.id
    }

    /// Keeps the split consistent when the active file changes (tab click, open, close).
    func splitActiveChanged(from old: EditorDocument.ID?) {
        guard let other = splitOtherID, let old, activeDocumentID != old else { return }
        guard let new = activeDocumentID, documents.contains(where: { $0.id == old }) else {
            if activeDocumentID == nil || activeDocumentID == other { splitOtherID = nil }
            return
        }
        if new == other {
            // The other pane's file was chosen: focus moves across, the old active file stays where it was.
            splitOtherID = old
            splitActiveOnRight.toggle()
        }
        // Otherwise the focused pane now shows the new file and the other pane is unchanged.
    }
}
