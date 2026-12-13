import AppKit
import SwiftTerm
import SwiftUI

/// VS Code-style bottom panel: a drag handle, glass tabs for each shell, and the active terminal.
struct TerminalPanel: View {
    @Bindable var model: TerminalPanelModel
    let maxHeight: CGFloat
    let directory: URL?
    @Namespace private var glassNamespace
    @State private var dragStart: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            resizeHandle
            header
            if let session = model.active {
                TerminalHost(session: session, focusRequest: model.focusRequest)
                    .id(session.id)
                    .padding(.leading, 10)
                    .background(Color(nsColor: EditorTheme.current().background))
            } else {
                Color(nsColor: EditorTheme.current().background)
            }
        }
        .frame(height: min(max(model.height, 120), maxHeight))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal.panel")
    }

    /// The top edge: drag to resize, like VS Code's sash.
    private var resizeHandle: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(height: 1)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? model.height
                        dragStart = start
                        model.height = min(max(start - value.translation.height, 120), maxHeight)
                    }
                    .onEnded { _ in dragStart = nil }
            )
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("TERMINAL")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 2) {
                        ForEach(Array(model.sessions.enumerated()), id: \.element.id) { index, session in
                            TerminalTab(
                                session: session, index: index + 1, isActive: session.id == model.active?.id,
                                namespace: glassNamespace, model: model
                            )
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollIndicators(.never)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                panelButton("New Terminal", symbol: "plus", help: "New Terminal (⌃⇧`)") { model.newTerminal(in: directory) }
                panelButton("Kill Terminal", symbol: "trash", help: "Kill Terminal") { model.kill() }
                    .disabled(model.active == nil)
                panelButton("Hide Panel", symbol: "chevron.down", help: "Hide Panel (⌃`)") { model.isVisible = false }
            }
            .padding(.trailing, 8)
        }
        .frame(height: 34)
    }

    private func panelButton(_ title: String, symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.ulnaIcon(inset: 3))
            .frame(width: 26, height: 24)
            .contentShape(Rectangle())
            .help(help)
            .accessibilityIdentifier("terminal.\(symbol)")
    }
}

private struct TerminalTab: View {
    let session: TerminalSession
    let index: Int
    let isActive: Bool
    let namespace: Namespace.ID
    let model: TerminalPanelModel
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "terminal")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(model.sessions.count > 1 ? "\(index): \(session.title)" : session.title)
                .font(.callout)
                .lineLimit(1)
            Button("Kill", systemImage: "xmark") { model.kill(session) }
                .labelStyle(.iconOnly)
                .buttonStyle(.ulnaIcon(inset: 2, circular: true))
                .font(.caption2.weight(.bold))
                .frame(width: 14, height: 14)
                .opacity(isHovering || isActive ? 1 : 0)
                .help("Kill Terminal")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .contentShape(.capsule)
        .ulnaGlassEffect(isActive ? .regular.interactive() : .identity, in: .capsule)
        .glassEffectID(isActive ? "activeTerminal" : session.id.uuidString, in: namespace)
        .onHover { isHovering = $0 }
        .onTapGesture { withAnimation(.snappy) { model.activate(session) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// Hosts a session's long-lived terminal view.
private struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession
    let focusRequest: Int

    func makeNSView(context: Context) -> TerminalContainerView {
        let container = TerminalContainerView()
        container.show(session.view)
        return container
    }

    func updateNSView(_ container: TerminalContainerView, context: Context) {
        container.show(session.view)
        if container.lastFocusRequest != focusRequest {
            container.lastFocusRequest = focusRequest
            container.focusTerminal()
        }
    }
}

/// Keeps the terminal filling its space and repaints it when light/dark changes.
final class TerminalContainerView: NSView {
    var lastFocusRequest = -1
    private var wantsFocus = false

    /// Focuses now if in a window, otherwise as soon as SwiftUI puts us in one.
    func focusTerminal() {
        wantsFocus = true
        DispatchQueue.main.async { [weak self] in self?.applyFocusIfPossible() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyFocusIfPossible()
    }

    private func applyFocusIfPossible() {
        guard wantsFocus, let window, let terminal = subviews.first else { return }
        if window.makeFirstResponder(terminal) { wantsFocus = false }
    }

    func show(_ terminal: NSView) {
        guard terminal.superview !== self else { return }
        subviews.forEach { $0.removeFromSuperview() }
        terminal.removeFromSuperview()
        terminal.frame = bounds
        terminal.autoresizingMask = [.width, .height]
        addSubview(terminal)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        for case let terminal as TerminalView in subviews { TerminalAppearance.apply(to: terminal) }
    }
}
