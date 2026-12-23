import SwiftUI

/// Open editors as glass capsules. The active tab's glass morphs between tabs.
struct TabBar: View {
    @Bindable var workspace: WorkspaceModel
    @Namespace private var glassNamespace

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 2) {
                        ForEach(workspace.documents) { document in
                            TabItem(
                                document: document,
                                isActive: document.id == workspace.activeDocumentID,
                                namespace: glassNamespace,
                                workspace: workspace
                            )
                            .id(document.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
            .scrollIndicators(.never)
            .onChange(of: workspace.activeDocumentID) { _, id in
                guard let id else { return }
                withAnimation(.snappy) { proxy.scrollTo(id) }
            }
        }
        .frame(height: 42)
        .accessibilityIdentifier("tabBar")
    }
}

private struct TabItem: View {
    let document: EditorDocument
    let isActive: Bool
    let namespace: Namespace.ID
    let workspace: WorkspaceModel
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            FileIconView(url: document.url, size: 13)
            Text(document.name)
                .font(.callout)
                .lineLimit(1)
            closeOrDirty
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .contentShape(.capsule)
        .ulnaGlassEffect(isActive ? .regular.interactive() : .identity, in: .capsule)
        .glassEffectID(isActive ? "activeTab" : document.id.uuidString, in: namespace)
        .background {
            if isHovering && !isActive {
                Capsule().fill(.quaternary.opacity(0.6))
            }
        }
        .foregroundStyle(isActive ? .primary : .secondary)
        .onHover { isHovering = $0 }
        .onTapGesture { withAnimation(.snappy) { workspace.activate(document) } }
        .contextMenu {
            Button("Close") { workspace.requestClose(document) }
            Button("Close Others") { workspace.closeOthers(than: document) }
            Divider()
            Button("Local History…") {
                workspace.activate(document)
                workspace.showLocalHistory()
            }
            Button("Open to the Side") { workspace.openToSide(document) }
                .disabled(document.id == workspace.activeDocumentID && workspace.documents.count < 2)
            Divider()
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(document.url.path, forType: .string)
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([document.url]) }
        }
        .help(workspace.relativePath(document.url))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(document.isDirty ? "\(document.name), edited" : document.name)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("tab.\(document.name)")
    }

    @ViewBuilder private var closeOrDirty: some View {
        let showDot = document.isDirty && !isHovering
        Button {
            workspace.requestClose(document)
        } label: {
            Image(systemName: showDot ? "circle.fill" : "xmark")
                .font(.system(size: showDot ? 7 : 9, weight: .bold))
                .frame(width: 16, height: 16)
                .contentShape(.circle)
        }
        .buttonStyle(.ulnaIcon(inset: 0, circular: true))
        .foregroundStyle(.secondary)
        .opacity(isActive || isHovering || document.isDirty ? 1 : 0)
        .accessibilityLabel("Close \(document.name)")
    }
}
