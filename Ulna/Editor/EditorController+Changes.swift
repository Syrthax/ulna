import AppKit
import UlnaCore

/// Gutter change markers (against the committed text), merge-conflict handling, and restoring a saved view.
extension EditorController {
    enum ChangeMarker { case added, modified, deletedAbove }

    // MARK: - Change markers

    func setChangeRegions(_ regions: [LineChangeRegion]) {
        guard regions != changeRegions else { return }
        changeRegions = regions
        ruler.needsDisplay = true
    }

    /// The marker for a line: inside an added or modified block, or directly below removed lines.
    func changeMarker(ofLine line: Int) -> ChangeMarker? {
        // Regions are sorted by their first line: find the last one starting at or before `line`.
        var low = 0
        var high = changeRegions.count
        while low < high {
            let mid = (low + high) / 2
            if changeRegions[mid].lines.lowerBound <= line { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let region = changeRegions[low - 1]
        switch region.kind {
        case .deleted: return region.lines.lowerBound == line ? .deletedAbove : nil
        case .added: return region.lines.contains(line) ? .added : nil
        case .modified: return region.lines.contains(line) ? .modified : nil
        }
    }

    /// Moves the caret to the next (or previous) changed block, wrapping around.
    func goToChange(forward: Bool) {
        guard !changeRegions.isEmpty else { return }
        let line = lineIndex.line(containing: textView.selectedRange().location)
        let starts = changeRegions.map(\.lines.lowerBound)
        let target = forward ? (starts.first { $0 > line } ?? starts[0]) : (starts.last { $0 < line } ?? starts[starts.count - 1])
        goToLine(target)
    }

    private func goToLine(_ line: Int) {
        let starts = lineIndex.lineStarts
        let clamped = min(max(line, 0), starts.count - 1)
        let range = NSRange(location: starts[clamped], length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
    }

    // MARK: - Merge conflicts

    func refreshConflicts() {
        let found = ConflictParser.mayContainConflicts(textView.string) ? ConflictParser.blocks(in: textView.string) : []
        guard found != conflicts else { return }
        conflicts = found
        overlay.needsDisplay = true
    }

    /// Replaces a whole conflict block (markers included) with one side, both, or the base. One undo step.
    func resolveConflict(_ block: ConflictBlock, as resolution: ConflictBlock.Resolution) {
        applyEdits([conflictEdit(block, resolution)])
    }

    private func conflictEdit(_ block: ConflictBlock, _ resolution: ConflictBlock.Resolution) -> (range: NSRange, text: String) {
        let text = textView.string
        let lines = text.components(separatedBy: "\n")
        let starts = lineIndex.lineStarts
        let length = (text as NSString).length
        guard block.end < lines.count, block.end < starts.count else { return (NSRange(location: 0, length: 0), "") }
        let from = starts[block.start]
        let followed = block.end + 1 < starts.count
        let to = followed ? starts[block.end + 1] : length
        let replacement = block.replacement(resolution, in: lines)
        let newText = followed ? replacement.map { $0 + "\n" }.joined() : replacement.joined(separator: "\n")
        return (NSRange(location: from, length: to - from), newText)
    }

    /// Resolves every conflict in the file the same way, as one undo step.
    func resolveAllConflicts(as resolution: ConflictBlock.Resolution) {
        guard !conflicts.isEmpty else { return }
        applyEdits(conflicts.map { conflictEdit($0, resolution) })
    }

    /// The conflict containing the caret, or the next one after it.
    func conflictAtCaret() -> ConflictBlock? {
        let line = lineIndex.line(containing: textView.selectedRange().location)
        return conflicts.first { $0.lines.contains(line) }
    }

    func goToConflict(forward: Bool) {
        guard !conflicts.isEmpty else { return }
        let line = lineIndex.line(containing: textView.selectedRange().location)
        let starts = conflicts.map(\.start)
        goToLine(forward ? (starts.first { $0 > line } ?? starts[0]) : (starts.last { $0 < line } ?? starts[starts.count - 1]))
    }

    // MARK: - VoiceOver

    /// Names the editor after its file and offers the actions that otherwise live in the gutter or on the pointer.
    func updateAccessibility() {
        textView.setAccessibilityLabel(document.map { "Editor, \($0.name)" } ?? "Editor")
        textView.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Next Change") { [weak self] in self?.goToChange(forward: true); return true },
            NSAccessibilityCustomAction(name: "Previous Change") { [weak self] in self?.goToChange(forward: false); return true },
            NSAccessibilityCustomAction(name: "Fold Block") { [weak self] in self?.foldAtCaret(); return true },
            NSAccessibilityCustomAction(name: "Unfold Block") { [weak self] in self?.unfoldAtCaret(); return true },
            NSAccessibilityCustomAction(name: "Next Merge Conflict") { [weak self] in self?.goToConflict(forward: true); return true },
        ])
    }

    // MARK: - Saved view

    func restoreView(cursor: Int, scrollY: Double) {
        let range = lineIndex.clamp(NSRange(location: cursor, length: 0))
        textView.setSelectedRange(range)
        // The view has no size until it is on screen: scroll once layout has happened.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self else { return }
            if scrollY > 0 {
                // The leftmost position is not 0: the line-number ruler floats over the clip view's left inset.
                let clip = self.scrollView.contentView
                clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: scrollY))
                self.scrollView.reflectScrolledClipView(self.scrollView.contentView)
            } else {
                self.textView.scrollRangeToVisible(range)
            }
        }
    }
}
