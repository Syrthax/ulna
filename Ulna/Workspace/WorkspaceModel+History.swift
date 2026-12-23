import Foundation
import SwiftUI
import UlnaCore

/// Local history: every save is kept outside the project, and any earlier state can be brought back for review.
extension WorkspaceModel {
    /// Called around a save: the text that was on disk, then the text just written.
    func recordHistory(previous: String?, saved: String, for url: URL) {
        Task.detached(priority: .utility) {
            let history = LocalHistory.standard
            if let previous { history.record(previous, for: url) }
            history.record(saved, for: url)
        }
    }

    /// Lists the active file's saved versions in the palette; picking one shows it as a reviewable change.
    func showLocalHistory() {
        guard let document = activeDocument else { return }
        let versions = LocalHistory.standard.versions(for: document.url)
        guard !versions.isEmpty else {
            notice = Notice(title: "No Local History Yet",
                            message: "Ulna keeps a copy of “\(document.name)” every time you save it. Save it once to start its history.")
            return
        }
        let relative = RelativeDateTimeFormatter()
        let absolute = DateFormatter()
        absolute.dateStyle = .medium
        absolute.timeStyle = .short
        let items = versions.enumerated().map { offset, version in
            PickerItem(
                id: offset,
                title: relative.localizedString(for: version.date, relativeTo: Date()).capitalizedFirst,
                detail: absolute.string(from: version.date) + (offset == 0 ? " · latest save" : ""),
                symbol: "clock.arrow.circlepath",
                action: { [weak self, weak document] in
                    guard let self, let document else { return }
                    self.restore(version, in: document)
                }
            )
        }
        picker = PalettePicker(prompt: "Local history of \(document.name): pick a version to compare and restore", items: items)
        palette = .picker
    }

    /// Puts the version's text in the editor as one undoable edit, shown as a review: Accept keeps it, Undo goes back.
    private func restore(_ version: LocalHistoryVersion, in document: EditorDocument) {
        guard let text = LocalHistory.standard.text(of: version) else {
            notice = Notice(title: "Can’t Read That Version", message: "The saved copy is missing or unreadable.")
            return
        }
        let editor = document.editor
        let current = editor.text
        guard text != current else {
            toasts.show(Toast(title: "Nothing to Restore", message: "That version matches the file as it is now.",
                              symbol: "checkmark.circle.fill", tint: .green))
            return
        }
        activate(document)
        guard editor.applyEdits([(NSRange(location: 0, length: (current as NSString).length), text)]) else { return }
        editor.beginReview(base: current, label: "from local history")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
