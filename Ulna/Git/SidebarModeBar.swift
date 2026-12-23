import SwiftUI

enum SidebarMode: String, CaseIterable, Identifiable {
    case files, search, git, testing, extensions, debug
    /// An extension's own sidebar container (chosen from the toolbar, not the bar below).
    case container
    var id: String { rawValue }

    var title: String {
        switch self {
        case .files: "Explorer"
        case .search: "Search"
        case .git: "Source Control"
        case .testing: "Testing"
        case .extensions: "Extensions"
        case .debug: "Run & Debug"
        case .container: "Extension"
        }
    }
}

/// Switches the sidebar between its modes: one Liquid Glass bar with a glass thumb that slides to the chosen
/// mode, like the tab bars on iPhone. Click a mode, or press anywhere on the bar and slide: the thumb follows the
/// pointer, ticks (trackpad haptics) as it crosses each mode, and settles on release. Fills the sidebar's width.
struct SidebarModeBar: View {
    @Bindable var workspace: WorkspaceModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The thumb's centre while sliding; nil when it rests on the selected mode.
    @State private var dragX: CGFloat?
    /// The mode under the thumb while sliding (for the haptic tick and the icon highlight).
    @State private var hovered: SidebarMode?
    /// The bar's inner width: it fills the sidebar, so the segments grow and shrink with it.
    @State private var trackWidth: CGFloat = 228

    private struct Item {
        let mode: SidebarMode
        let help: String
        let id: String
    }

    private static let items: [Item] = [
        Item(mode: .files, help: "Explorer (⇧⌘E)", id: "sidebar.mode.files"),
        Item(mode: .search, help: "Search (⇧⌘F)", id: "sidebar.mode.search"),
        Item(mode: .git, help: "Source Control (⌃⇧G)", id: "sidebar.mode.git"),
        Item(mode: .testing, help: "Testing", id: "sidebar.mode.testing"),
        Item(mode: .extensions, help: "Extensions (⇧⌘X)", id: "sidebar.mode.extensions"),
        Item(mode: .debug, help: "Run & Debug (⇧⌘D)", id: "sidebar.mode.debug"),
    ]

    private static let height: CGFloat = 32
    private static let inset: CGFloat = 3

    private var selectedIndex: Int? { Self.items.firstIndex { $0.mode == workspace.sidebarMode } }
    private var segment: CGFloat { max(trackWidth / CGFloat(Self.items.count), 24) }
    private var springy: Animation? { reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.78) }

    var body: some View {
        bar
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .padding(.top, 4)
    }

    private var bar: some View {
        ZStack(alignment: .leading) {
            thumb
            HStack(spacing: 0) {
                ForEach(Self.items, id: \.mode) { item in
                    icon(item)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trackWidth = $0 }
        .padding(Self.inset)
        .frame(height: Self.height + Self.inset * 2)
        .ulnaGlassEffect(.regular, in: .capsule)
        .contentShape(.capsule)
        .gesture(slide)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    /// The selection: a lighter, neutral glass pill under an accent-coloured icon (as in iOS tab bars; an accent
    /// pill under an accent icon hid the icon). Grows slightly while held, like a lifted thumb.
    @ViewBuilder private var thumb: some View {
        if let centre = dragX ?? selectedIndex.map({ (CGFloat($0) + 0.5) * segment }) {
            let lifted = dragX != nil
            Capsule()
                .fill(Color.primary.opacity(lifted ? 0.08 : 0.12))
                .ulnaGlassEffect(.regular.interactive(), in: .capsule)
                .frame(width: segment, height: Self.height)
                .scaleEffect(lifted ? 1.08 : 1)
                .offset(x: centre - segment / 2)
                .allowsHitTesting(false)
        }
    }

    private func icon(_ item: Item) -> some View {
        let lit = (dragX == nil ? workspace.sidebarMode : hovered) == item.mode
        return Group {
            switch item.mode {
            case .git: GitLogo().frame(width: 17, height: 17)
            case .search: Image(systemName: "magnifyingglass").font(.system(size: 14))
            case .testing: Image(systemName: "testtube.2").font(.system(size: 14))
            case .extensions: Image(systemName: "puzzlepiece.extension").font(.system(size: 14))
            case .debug: Image(systemName: "ladybug").font(.system(size: 14))
            default: Image(systemName: "doc.on.doc").font(.system(size: 14))
            }
        }
        .foregroundStyle(lit ? Color.accentColor : Color.secondary)
        .scaleEffect(lit && dragX != nil ? 1.12 : 1)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
        .overlay(alignment: .topTrailing) { if item.mode == .git { badge } }
        .contentShape(.rect)
        .help(item.help)
        .accessibilityElement()
        .accessibilityLabel(item.mode.title)
        .accessibilityAddTraits(workspace.sidebarMode == item.mode ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(item.mode) }
        .accessibilityIdentifier(item.id)
    }

    @ViewBuilder private var badge: some View {
        if workspace.git.changeCount > 0 {
            Text("\(min(workspace.git.changeCount, 99))")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 14, minHeight: 14)
                .background(Color.accentColor, in: .capsule)
                .offset(x: 2, y: -4)
                .allowsHitTesting(false)
        }
    }

    private func mode(at x: CGFloat) -> SidebarMode {
        let index = Int((x - Self.inset) / segment)
        return Self.items[min(max(index, 0), Self.items.count - 1)].mode
    }

    /// A press anywhere on the bar: a click selects, a slide carries the thumb along.
    private var slide: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let under = mode(at: value.location.x)
                if abs(value.translation.width) > 3 || dragX != nil {
                    let half = segment / 2
                    let limit = segment * CGFloat(Self.items.count) - half
                    let centre = min(max(value.location.x - Self.inset, half), limit)
                    if dragX == nil { withAnimation(springy) { dragX = centre } } else { dragX = centre }
                }
                if under != hovered {
                    // Crossed into the next mode while sliding. Never on a plain click: the trackpad's own click is
                    // the feedback there, and a second tap on top of it felt doubled.
                    if hovered != nil, dragX != nil { Haptics.align() }
                    hovered = under
                }
            }
            .onEnded { value in
                let target = mode(at: value.location.x)
                withAnimation(springy) {
                    dragX = nil
                    hovered = nil
                }
                select(target)
            }
    }

    private func select(_ mode: SidebarMode) {
        guard workspace.sidebarMode != mode else { return }
        withAnimation(springy) { workspace.sidebarMode = mode }
    }
}
