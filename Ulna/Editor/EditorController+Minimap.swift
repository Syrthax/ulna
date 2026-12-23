import AppKit
import UlnaCore

extension EditorController {
    /// The lines the editor shows now, from TextKit's own viewport: asking the text view for positions would
    /// force layout, which must never happen while drawing.
    func visibleLineRange() -> ClosedRange<Int> {
        let index = lineIndex
        guard let layoutManager = textView.textLayoutManager,
              let content = layoutManager.textContentManager,
              let viewport = layoutManager.textViewportLayoutController.viewportRange else { return 0...0 }
        let documentStart = content.documentRange.location
        var first = index.line(containing: index.clamp(content.offset(from: documentStart, to: viewport.location)))
        var last = index.line(containing: index.clamp(content.offset(from: documentStart, to: viewport.endLocation)))
        // The viewport includes some overdraw above and below; trim it to what the clip view shows.
        let clip = scrollView.contentView.bounds
        var top: CGFloat?, bottom: CGFloat?
        layoutManager.enumerateTextLayoutFragments(from: viewport.location, options: [.ensuresExtraLineFragment]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > clip.maxY { return false }
            let offset = content.offset(from: documentStart, to: fragment.rangeInElement.location)
            if frame.maxY > clip.minY, top == nil { top = CGFloat(offset) }
            bottom = CGFloat(offset)
            return true
        }
        if let top { first = index.line(containing: index.clamp(Int(top))) }
        if let bottom { last = index.line(containing: index.clamp(Int(bottom))) }
        return first...max(first, last)
    }

    /// Where a line starts in the text view, laying it out if needed (TextKit 2 lays out lazily).
    func yOfLine(_ line: Int) -> CGFloat {
        let index = lineIndex
        let safe = min(max(line, 0), index.lineCount - 1)
        let range = index.contentRange(ofLine: safe)
        guard let layoutManager = textView.textLayoutManager,
              let textRange = textRange(for: NSRange(location: range.location, length: 0)) else {
            return CGFloat(safe) / CGFloat(max(index.lineCount, 1)) * textView.frame.height
        }
        layoutManager.ensureLayout(for: textRange)
        guard let fragment = layoutManager.textLayoutFragment(for: textRange.location) else {
            return CGFloat(safe) / CGFloat(max(index.lineCount, 1)) * textView.frame.height
        }
        return fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y
    }

    func refreshMinimap() {
        guard minimapVisible else { return }
        minimap.needsDisplay = true
    }

    var minimapVisible: Bool { Preferences.minimap }
}
