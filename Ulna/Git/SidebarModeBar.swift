import SwiftUI

enum SidebarMode: String, CaseIterable, Identifiable {
    case files, search, git, extensions, debug
    /// An extension's own sidebar container (chosen from the toolbar, not the bar below).
    case container
    var id: String { rawValue }

    var title: String {
        switch self {
        case .files: "Explorer"
        case .search: "Search"
        case .git: "Source Control"
        case .extensions: "Extensions"
        case .debug: "Run & Debug"
        case .container: "Extension"
        }
    }
}

/// Switches the sidebar between the file explorer and source control. Floats at the bottom of the sidebar.
struct SidebarModeBar: View {
    @Bindable var workspace: WorkspaceModel

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                modeButton(.files, help: "Explorer (⇧⌘E)", id: "sidebar.mode.files") {
                    Image(systemName: "doc.on.doc").font(.system(size: 14))
                }
                modeButton(.search, help: "Search (⇧⌘F)", id: "sidebar.mode.search") {
                    Image(systemName: "magnifyingglass").font(.system(size: 14))
                }
                modeButton(.git, help: "Source Control (⌃⇧G)", id: "sidebar.mode.git") {
                    GitLogo().frame(width: 17, height: 17)
                }
                modeButton(.extensions, help: "Extensions (⇧⌘X)", id: "sidebar.mode.extensions") {
                    Image(systemName: "puzzlepiece.extension").font(.system(size: 14))
                }
                modeButton(.debug, help: "Run & Debug (⇧⌘D)", id: "sidebar.mode.debug") {
                    Image(systemName: "ladybug").font(.system(size: 14))
                }
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .padding(.top, 4)
        .overlay(alignment: .topLeading) { badge }
    }

    /// Drawn outside the glass container so the glass never covers it. Sits on the Git button's top-right corner.
    @ViewBuilder private var badge: some View {
        if workspace.git.changeCount > 0 {
            Text("\(min(workspace.git.changeCount, 99))")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 14, minHeight: 14)
                .background(Color.accentColor, in: .capsule)
                .offset(x: 10 + 34 + 6 + 34 + 6 + 34 - 10, y: 0)
                .zIndex(1)
                .allowsHitTesting(false)
        }
    }

    private func modeButton<Label: View>(
        _ mode: SidebarMode, help: String, id: String, @ViewBuilder label: () -> Label
    ) -> some View {
        let selected = workspace.sidebarMode == mode
        return Button { workspace.sidebarMode = mode } label: {
            label()
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                .frame(width: 34, height: 28)
                .contentShape(.capsule)   // the whole pill is clickable, not just the icon's opaque pixels
        }
        .buttonStyle(.ulnaIcon(inset: 0, circular: true))
        .ulnaGlassEffect(selected ? .regular.tint(Color.accentColor.opacity(0.18)) : .regular, in: .capsule)
        .contentShape(.capsule)
        .help(help)
        .accessibilityLabel(mode.title)
        .accessibilityIdentifier(id)
    }
}
