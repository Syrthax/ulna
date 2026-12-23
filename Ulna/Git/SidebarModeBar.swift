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
/// pointer, ticks (trackpad haptics) as it crosses each mode, and settles on release.
struct SidebarModeBar: View {
    @Bindable var workspace: WorkspaceModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The thumb's centre while sliding; nil when it rests on the selected mode.
    @State private var dragX: CGFloat?
    /// The mode under the thumb while sliding (for the haptic tick and the icon highlight).
    @State private var hovered: SidebarMode?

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

    private static let segment: CGFloat = 38
    private static let height: CGFloat = 32
    private static let inset: CGFloat = 3

    private var selectedIndex: Int? { Self.items.firstIndex { $0.mode == workspace.sidebarMode } }
    private var springy: Animation? { reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.78) }

    var body: some View {
        HStack {
            bar
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .padding(.top, 4)
    }

    private var bar: some View {
        let width = Self.segment * CGFloat(Self.items.count)
        return ZStack(alignment: .leading) {
            thumb
            HStack(spacing: 0) {
                ForEach(Self.items, id: \.mode) { item in
                    icon(item)
                }
            }
        }
        .padding(Self.inset)
        .frame(width: width + Self.inset * 2, height: Self.height + Self.inset * 2)
        .ulnaGlassEffect(.regular, in: .capsule)
        .contentShape(.capsule)
        .gesture(slide)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    /// The selection: a lighter, tinted glass pill. Grows slightly while held, like a lifted iOS tab thumb.
    @ViewBuilder private var thumb: some View {
        if let centre = dragX ?? selectedIndex.map({ (CGFloat($0) + 0.5) * Self.segment }) {
            let lifted = dragX != nil
            Capsule()
                .fill(Color.accentColor.opacity(lifted ? 0.16 : 0.22))
                .ulnaGlassEffect(.regular.tint(Color.accentColor.opacity(0.18)).interactive(), in: .capsule)
                .frame(width: Self.segment, height: Self.height)
                .scaleEffect(lifted ? 1.12 : 1)
                .offset(x: centre - Self.segment / 2)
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
        .frame(width: Self.segment, height: Self.height)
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
        let index = Int((x - Self.inset) / Self.segment)
        return Self.items[min(max(index, 0), Self.items.count - 1)].mode
    }

    /// A press anywhere on the bar: a click selects, a slide carries the thumb along.
    private var slide: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let under = mode(at: value.location.x)
                if abs(value.translation.width) > 3 || dragX != nil {
                    let half = Self.segment / 2
                    let limit = Self.segment * CGFloat(Self.items.count) - half
                    let centre = min(max(value.location.x - Self.inset, half), limit)
                    if dragX == nil { withAnimation(springy) { dragX = centre } } else { dragX = centre }
                }
                if under != hovered {
                    if hovered != nil { Haptics.align() }   // Crossed into the next mode.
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
        Haptics.confirm()
        withAnimation(springy) { workspace.sidebarMode = mode }
    }
}
