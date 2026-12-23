import AppKit
import UlnaCore

/// Reviewing a change that arrived from disk, git style: added lines tinted green, removed lines shown in red where
/// they used to be, and two small buttons in the corner — keep the change, or put the old text back.
///
/// Nothing here touches the document's own text except Undo. The red lines are drawn by the overlay into space
/// reserved with paragraph spacing, so they never become part of the file.
extension EditorController {
    /// Most removed lines shown per change; the rest is summarised.
    static let reviewLineCap = 40

    var isReviewing: Bool { reviewBase != nil }


    /// Starts (or extends) a review. When one is already open the original text stays the baseline, so several
    /// saves in a row read as one change.
    func beginReview(base: String, label: String = "on disk") {
        if reviewBase == nil { reviewBase = base }
        reviewBar.sourceLabel = label
        refreshReview()
    }

    func refreshReview() {
        reviewTask?.cancel()
        guard let base = reviewBase else { return clearReviewVisuals() }
        let current = textView.string
        if current == base { return endReview() }
        reviewTask = Task { [weak self] in
            let regions = await Task.detached(priority: .userInitiated) { LineDiff.regions(old: base, new: current) }.value
            guard !Task.isCancelled, let self, self.reviewBase != nil else { return }
            if regions.isEmpty { return self.endReview() }
            self.reviewRegions = regions
            self.applyReviewSpacing()
            self.reviewBar.update(changes: regions.count)
            self.showReviewBar()
            self.overlay.needsDisplay = true
            // The spacing changes layout asynchronously; draw again once it has settled.
            DispatchQueue.main.async { [weak self] in
                self?.overlay.needsDisplay = true
                self?.ruler.needsDisplay = true
            }
        }
    }

    /// Keep the change: forget the old text.
    func acceptReview() {
        endReview()
        focus()
    }

    /// Put the old text back. One undoable edit, so ⌘Z brings the change back; the file counts as edited, and
    /// saving writes the old text over the disk's.
    func undoReview() {
        guard let base = reviewBase else { return }
        reviewBase = nil
        reviewTask?.cancel()
        clearReviewVisuals()
        let length = (textView.string as NSString).length
        applyEdits([(range: NSRange(location: 0, length: length), text: base)])
        focus()
    }

    func endReview() {
        reviewBase = nil
        reviewTask?.cancel()
        clearReviewVisuals()
    }

    private func clearReviewVisuals() {
        let hadRegions = !reviewRegions.isEmpty
        reviewRegions = []
        reviewBar.removeFromSuperview()
        if hadRegions {
            if let storage = textView.textStorage {
                storage.beginEditing()
                storage.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: storage.length))
                storage.endEditing()
            }
            relayoutAfterSpacingChange()
            // Code lenses lost their room with the review's; give it back.
            resetCodeLensSpacing()
            let lenses = codeLenses
            codeLenses = []
            applyCodeLenses(lenses)
        }
    }

    /// Paragraph spacing changed behind TextKit's back: throw its layout away and redo it, so the text, the line
    /// numbers, the caret and the overlay all agree again (otherwise gaps linger after Accept).
    func relayoutAfterSpacingChange() {
        if let layout = textView.textLayoutManager {
            layout.invalidateLayout(for: layout.documentRange)
            if lineIndex.lineCount <= 5000 { layout.ensureLayout(for: layout.documentRange) } else { layout.textViewportLayoutController.layoutViewport() }
        }
        textView.needsDisplay = true
        ruler.needsDisplay = true
        overlay.needsDisplay = true
    }

    private func showReviewBar() {
        reviewBar.onAccept = { [weak self] in self?.acceptReview() }
        reviewBar.onUndo = { [weak self] in self?.undoReview() }
        reviewBar.translatesAutoresizingMaskIntoConstraints = true
        textView.floatingControl = reviewBar
        let size = reviewBar.fittingSize
        let bounds = scrollView.bounds
        // Top-right corner, whichever way the scroll view's coordinates run (they are flipped inside the editor).
        let top = scrollView.isFlipped ? scrollView.contentInsets.top + 10 : bounds.maxY - scrollView.contentInsets.top - size.height - 10
        reviewBar.frame = NSRect(x: bounds.maxX - size.width - 22, y: top, width: size.width, height: size.height)
        reviewBar.autoresizingMask = scrollView.isFlipped ? [.minXMargin, .maxYMargin] : [.minXMargin, .minYMargin]
        if reviewBar.superview == nil { scrollView.addSubview(reviewBar, positioned: .above, relativeTo: nil) }
    }

    // MARK: - Geometry

    var reviewLineHeight: CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: theme.font)) }

    /// How many rows a region's removed text takes: capped, plus one for "… N more".
    static func reviewRows(for region: LineChangeRegion) -> Int {
        min(region.removedCount, reviewLineCap) + (region.removedCount > reviewLineCap ? 1 : 0)
    }

    /// Where the room for a region's removed lines is: above `line`, or below it when there is no text to carry
    /// the spacing (a change at the very end of the file).
    func reviewGap(for region: LineChangeRegion) -> (line: Int, above: Bool)? {
        guard region.removedCount > 0 else { return nil }
        let starts = lineIndex.lineStarts
        let length = (textView.string as NSString).length
        let line = region.lines.lowerBound
        if starts.indices.contains(line), starts[line] < length { return (line, true) }
        let previous = min(line, starts.count) - 1
        if previous >= 0, starts[previous] < length { return (previous, false) }
        return nil
    }

    private func applyReviewSpacing() {
        guard let storage = textView.textStorage else { return }
        let starts = lineIndex.lineStarts
        let height = reviewLineHeight
        storage.beginEditing()
        storage.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: storage.length))
        resetCodeLensSpacing()
        for region in reviewRegions {
            guard let gap = reviewGap(for: region) else { continue }
            let style = NSMutableParagraphStyle()
            let room = height * CGFloat(Self.reviewRows(for: region))
            if gap.above { style.paragraphSpacingBefore = room } else { style.paragraphSpacing = room }
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: starts[gap.line], length: 1))
        }
        storage.endEditing()
        relayoutAfterSpacingChange()
    }
}

/// "Review · 3 changes   [Undo] [Accept]" — a small pill pinned to the editor's top-right corner.
final class ReviewBar: NSView {
    var onAccept: (() -> Void)?
    var onUndo: (() -> Void)?
    var sourceLabel = "on disk"
    private let label = NSTextField(labelWithString: "")
    private let glass = NSGlassEffectView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        let undo = button("Undo", symbol: "arrow.uturn.backward", tint: .systemRed, action: #selector(undoTapped))
        let accept = button("Accept", symbol: "checkmark", tint: .systemGreen, action: #selector(acceptTapped))
        let stack = NSStackView(views: [label, undo, accept])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 6)
        glass.cornerRadius = 12
        glass.contentView = stack
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityIdentifier("editor.reviewBar")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(changes: Int) {
        let noun = changes == 1 ? "change" : "changes"
        label.stringValue = "\(changes) \(noun) \(sourceLabel)"
        setFrameSize(fittingSize)
    }

    override var fittingSize: NSSize { glass.fittingSize }

    private func button(_ title: String, symbol: String, tint: NSColor, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.contentTintColor = tint
        button.font = .systemFont(ofSize: 11, weight: .semibold)
        button.setAccessibilityLabel(title == "Undo" ? "Undo the changes from disk" : "Accept the changes from disk")
        return button
    }

    // The bar floats over the text view, whose I-beam cursor would otherwise show through the buttons.
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.arrow.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.arrow.set() }

    @objc private func acceptTapped() { onAccept?() }
    @objc private func undoTapped() { onUndo?() }
}
