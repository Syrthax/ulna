import SwiftUI

/// Shown when no folder is open: a glass card with Open Folder and recent folders.
struct WelcomeView: View {
    let workspace: WorkspaceModel
    @State private var recents = RecentFolders.all

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.tint)
                Text("Ulna")
                    .font(.largeTitle.weight(.semibold))
                Text("A native editor for your code")
                    .foregroundStyle(.secondary)
            }

            Button {
                FolderPicker.present(for: workspace)
            } label: {
                Label("Open Folder…", systemImage: "folder")
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .ulnaHoverLift()
            .accessibilityIdentifier("welcome.openFolder")

            Button {
                workspace.showRepositories = true
            } label: {
                Label("Open from GitHub…", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .ulnaHoverLift()
            .accessibilityIdentifier("welcome.github")

            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 8)
                    ForEach(recents.prefix(6), id: \.self) { url in
                        Button {
                            workspace.openFolder(url)
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                Text(url.lastPathComponent).fontWeight(.medium)
                                Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.ulnaIcon(inset: 0, cornerRadius: 8))
                    }
                }
                .frame(width: 380)
            }
        }
        .padding(36)
        .ulnaGlass(cornerRadius: 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { recents = RecentFolders.all }
    }
}

/// Shown when a folder is open but no file is.
struct EmptyEditorView: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                shortcut("Go to File", ShortcutStore.display(.goToFile))
                shortcut("Show All Commands", ShortcutStore.display(.commandPalette))
                shortcut("Open Folder", ShortcutStore.display(.openFolder))
            }
            .padding(18)
            .ulnaGlass(cornerRadius: 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func shortcut(_ title: String, _ keys: String) -> some View {
        HStack(spacing: 24) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(keys).font(.body.monospaced())
        }
        .frame(width: 240)
    }
}
