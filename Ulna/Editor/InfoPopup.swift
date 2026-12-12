import AppKit
import SwiftUI
import UlnaLSP

/// What a hover or signature popup shows, top to bottom.
enum InfoSection: Equatable {
    case diagnostic(DiagnosticSeverity, String)
    case markdown(String)
    /// A call signature with the current parameter emphasised (`active` is a range in `label`).
    case signature(label: String, active: NSRange?, counter: String?)

    /// The longest line, for sizing the popup.
    fileprivate var longestLine: (text: String, monospaced: Bool) {
        switch self {
        case .diagnostic(_, let text): (text, false)
        case .markdown(let text): (text.components(separatedBy: "\n").max { $0.count < $1.count } ?? "", false)
        case .signature(let label, _, _): (label, true)
        }
    }
}

/// A small Liquid Glass card placed inside the editor (not a separate window), like the completion popup. It never
/// takes focus or mouse events: it appears while the pointer rests on a symbol and goes when anything else happens.
final class InfoPopup: NSView {
    private let glass = NSGlassEffectView()
    private let hostingView = NSHostingView(rootView: InfoContentView(sections: [], width: 200))

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    var isShowing: Bool { !isHidden && superview != nil }

    init(identifier: String) {
        super.init(frame: .zero)
        glass.cornerRadius = 10
        glass.style = .regular
        glass.tintColor = NSColor.textBackgroundColor.withAlphaComponent(0.55)
        glass.contentView = hostingView
        addSubview(glass)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.shadowBlurRadius = 12
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        self.shadow = shadow
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier(identifier)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Shows `sections` next to `anchor` (container coordinates): below it, or above when `preferAbove` or when
    /// there's no room below.
    func show(_ sections: [InfoSection], in container: NSView, anchor: NSRect, preferAbove: Bool, bottomReserve: CGFloat) {
        guard !sections.isEmpty else { return dismiss() }
        if superview !== container {
            removeFromSuperview()
            container.addSubview(self, positioned: .above, relativeTo: nil)
        }
        let area = container.bounds
        let width = Self.width(for: sections, limit: area.width - 16)
        hostingView.rootView = InfoContentView(sections: sections, width: width)
        let fitting = hostingView.fittingSize
        let size = NSSize(width: width, height: min(max(fitting.height, 24), max(area.height - 16, 24)))
        let gap: CGFloat = 4
        let fitsBelow = anchor.maxY + gap + size.height <= area.maxY - bottomReserve
        let fitsAbove = anchor.minY - gap - size.height >= area.minY
        let above = (preferAbove && fitsAbove) || (!fitsBelow && fitsAbove)
        var origin = NSPoint(x: anchor.minX - 8, y: above ? anchor.minY - gap - size.height : anchor.maxY + gap)
        origin.x = max(area.minX + 8, min(origin.x, area.maxX - size.width - 8))
        origin.y = max(area.minY + 4, origin.y)
        frame = NSRect(origin: origin, size: size)
        glass.frame = NSRect(origin: .zero, size: size)
        hostingView.frame = glass.bounds
        isHidden = false
    }

    func dismiss() {
        isHidden = true
    }

    /// Width from the longest line (monospaced text is wider), within sensible limits so prose wraps.
    private static func width(for sections: [InfoSection], limit: CGFloat) -> CGFloat {
        var widest: CGFloat = 0
        for section in sections {
            let line = section.longestLine
            let font = line.monospaced ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 12)
            widest = max(widest, (line.text as NSString).size(withAttributes: [.font: font]).width)
        }
        return max(140, min(widest + 28, 520, max(limit, 140)))
    }
}

struct InfoContentView: View {
    let sections: [InfoSection]
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                switch section {
                case .diagnostic(let severity, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: Self.symbol(for: severity)).foregroundStyle(Self.tint(for: severity))
                        Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                case .markdown(let markdown):
                    MarkdownBlocks(markdown: markdown)
                case .signature(let label, let active, let counter):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(Self.signatureText(label, active: active)).fixedSize(horizontal: false, vertical: true)
                        if let counter {
                            Text(counter).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: 360, alignment: .top)
        .clipped()
    }

    private static func symbol(for severity: DiagnosticSeverity) -> String {
        switch severity {
        case .error: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .information: "info.circle.fill"
        case .hint: "lightbulb.fill"
        }
    }

    private static func tint(for severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .error: .red
        case .warning: .orange
        case .information, .hint: .blue
        }
    }

    private static func signatureText(_ label: String, active: NSRange?) -> AttributedString {
        var text = AttributedString(label)
        text.font = .system(size: 12, design: .monospaced)
        if let active, let range = Range(active, in: label), let attributed = Range(range, in: text) {
            text[attributed].font = .system(size: 12, weight: .bold, design: .monospaced)
            text[attributed].foregroundColor = .accentColor
            text[attributed].underlineStyle = .single
        }
        return text
    }
}

/// Hover Markdown: fenced code in monospace, paragraphs with inline styling, `---` as a divider.
private struct MarkdownBlocks: View {
    let markdown: String

    private enum Block {
        case code(String)
        case prose(String)
        case divider
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var prose: [String] = []
        var code: [String]?
        func flushProse() {
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { result.append(.prose(joined)) }
            prose = []
        }
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("```") {
                if let current = code {
                    result.append(.code(current.joined(separator: "\n")))
                    code = nil
                } else {
                    flushProse()
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else if line.trimmingCharacters(in: .whitespaces) == "---" {
                flushProse()
                result.append(.divider)
            } else {
                prose.append(line)
            }
        }
        if let code { result.append(.code(code.joined(separator: "\n"))) }
        flushProse()
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let code):
                    Text(code)
                        .font(.system(size: 12, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                case .prose(let text):
                    Text(Self.styled(text))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                case .divider:
                    Divider().opacity(0.5)
                }
            }
        }
    }

    private static func styled(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
