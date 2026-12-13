import SwiftUI
import UlnaCore

/// Extension marketplace (Open VSX): installed extensions on top, search results below.
struct ExtensionsSidebarView: View {
    @Bindable var model: ExtensionsModel
    let workspace: WorkspaceModel
    /// "m:<id>" for a marketplace row, "i:<id>" for an installed one.
    @State private var selection: String?

    var body: some View {
        List(selection: $selection) {
            if !model.installed.isEmpty, model.query.isEmpty {
                Section("Installed · \(model.installed.count)") {
                    ForEach(model.installed) { item in InstalledRow(item: item, model: model).tag("i:" + item.id) }
                }
            }
            Section(model.query.isEmpty ? "Popular on Open VSX" : "Results" + (model.total > 0 ? " · \(model.total)" : "")) {
                if let error = model.searchError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                } else if model.results.isEmpty && !model.isSearching {
                    Text("No extensions found").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.results) { item in MarketplaceRow(item: item, model: model).tag("m:" + item.id) }
            }
            Section {
                Text(
                    "Extensions come from open-vsx.org and run in a Node.js extension host (commands, messages, status bar, "
                        + "diagnostics). Only part of VS Code’s API is implemented: webviews, debuggers, terminals and tree views "
                        + "are not supported yet."
                )
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $model.query, placement: .sidebar, prompt: "Search Extensions")
        .overlay(alignment: .top) { if model.isSearching { ProgressView().controlSize(.small).padding(.top, 8) } }
        .task(id: model.query) { await model.search() }
        .onChange(of: selection) { _, key in
            guard let key else { return }
            if let found = model.results.first(where: { "m:" + $0.id == key }) {
                workspace.extensionDetail = found
            } else if let local = model.installed.first(where: { "i:" + $0.id == key }) {
                Task {
                    if let full = await OpenVSXClient.lookup(namespace: local.publisher, name: local.name) {
                        workspace.extensionDetail = full
                    } else {
                        NSWorkspace.shared.activateFileViewerSelecting([local.directory])
                    }
                }
            }
        }
        .onChange(of: workspace.extensionDetail) { _, detail in if detail == nil { selection = nil } }
        .alert("Extensions", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

private struct MarketplaceRow: View {
    let item: MarketplaceExtension
    let model: ExtensionsModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AsyncImage(url: item.files.icon.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
            }
            .frame(width: 34, height: 34)
            .clipShape(.rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.headline).lineLimit(1)
                if let text = item.description, !text.isEmpty { Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                Text(stats)
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            action
        }
        .padding(.vertical, 2)
        .help("\(item.id) \(item.version)")
    }

    private var stats: String {
        var parts = [item.namespace]
        if let count = item.downloadCount { parts.append("↓ " + count.formatted(.number.notation(.compactName))) }
        if let rating = item.averageRating, rating > 0 { parts.append("★ " + rating.formatted(.number.precision(.fractionLength(1)))) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var action: some View {
        if let state = model.downloads[item.id] {
            DownloadRing(state: state, size: 26, toggle: { model.togglePause(item.id) }, cancel: { model.cancelDownload(item.id) })
        } else if let version = model.installedVersion(of: item) {
            if version == item.version {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Installed")
            } else {
                Button("Update") { model.install(item) }.controlSize(.small).buttonStyle(.bordered).ulnaHoverLift()
            }
        } else {
            Button("Install") { model.install(item) }.controlSize(.small).buttonStyle(.bordered).ulnaHoverLift()
        }
    }
}

private struct InstalledRow: View {
    let item: InstalledExtension
    let model: ExtensionsModel

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.displayName).lineLimit(1)
                Text("\(item.publisher) · \(item.version)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contextMenu {
            Button("Uninstall", role: .destructive) { model.uninstall(item) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.directory]) }
        }
        .help(item.description)
    }
}
