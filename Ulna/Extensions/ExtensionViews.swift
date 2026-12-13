import AppKit
import Observation
import SwiftUI
import UlnaHost
import UlnaLSP

// MARK: - Model types

struct HostView: Hashable, Identifiable {
    var id: String
    var name: String
    /// "webview" or "tree".
    var type: String
}

/// An extension's sidebar container (what VS Code puts in the activity bar).
struct HostViewContainer: Hashable, Identifiable {
    var id: String
    var title: String
    var iconPath: String?
    var codicon: String?
    var extensionID: String
    var secondary: Bool
    var views: [HostView]

    init?(json: JSONValue) {
        guard let id = json["id"]?.string else { return nil }
        self.id = id
        title = json["title"]?.string ?? id
        iconPath = json["icon"]?.string
        codicon = json["codicon"]?.string
        extensionID = json["extensionID"]?.string ?? ""
        secondary = json["secondary"]?.bool ?? false
        views = (json["views"]?.array ?? []).compactMap { raw in
            guard let id = raw["id"]?.string else { return nil }
            return HostView(id: id, name: raw["name"]?.string ?? id, type: raw["type"]?.string ?? "tree")
        }
    }
}

/// Lazily loaded tree behind a `TreeDataProvider`.
@MainActor
@Observable
final class ExtensionTreeModel {
    struct Node: Identifiable, Hashable {
        var id: Int
        var label: String
        var description: String?
        var tooltip: String?
        var collapsible: Bool
        var expandedByDefault: Bool
        var hasCommand: Bool
        var icon: JSONValue?

        init?(json: JSONValue) {
            guard let handle = json["handle"]?.int else { return nil }
            id = handle
            label = json["label"]?.string ?? ""
            description = json["description"]?.string
            tooltip = json["tooltip"]?.string
            collapsible = (json["collapsible"]?.int ?? 0) != 0
            expandedByDefault = json["collapsible"]?.int == 2
            hasCommand = json["hasCommand"]?.bool ?? false
            icon = json["icon"]
        }
    }

    struct Row: Identifiable {
        var node: Node
        var depth: Int
        var id: Int { node.id }
    }

    private(set) var roots: [Node] = []
    private(set) var children: [Int: [Node]] = [:]
    var expanded: Set<Int> = []
    private(set) var isLoading = false
    @ObservationIgnored let fetch: (Int?) async -> [Node]
    @ObservationIgnored let invoke: (Int) -> Void

    init(fetch: @escaping (Int?) async -> [Node], invoke: @escaping (Int) -> Void) {
        self.fetch = fetch
        self.invoke = invoke
    }

    var rows: [Row] {
        var out: [Row] = []
        func add(_ nodes: [Node], depth: Int) {
            for node in nodes {
                out.append(Row(node: node, depth: depth))
                if expanded.contains(node.id), let kids = children[node.id] { add(kids, depth: depth + 1) }
            }
        }
        add(roots, depth: 0)
        return out
    }

    func reload() async {
        isLoading = true
        defer { isLoading = false }
        let top = await fetch(nil)
        var loaded: [Int: [Node]] = [:]
        for handle in expanded {
            let kids = await fetch(handle)
            if !kids.isEmpty { loaded[handle] = kids }
        }
        roots = top
        children = loaded
        expanded = expanded.filter { loaded[$0] != nil }
        for node in top where node.expandedByDefault && children[node.id] == nil {
            children[node.id] = await fetch(node.id)
            expanded.insert(node.id)
        }
    }

    func toggle(_ node: Node) async {
        if expanded.contains(node.id) {
            expanded.remove(node.id)
        } else {
            if children[node.id] == nil { children[node.id] = await fetch(node.id) }
            expanded.insert(node.id)
        }
    }
}

// MARK: - Icons

enum CodiconMap {
    static func symbol(_ id: String?) -> String {
        switch id {
        case "folder", "folder-opened", "symbol-folder": "folder"
        case "file", "file-text", "symbol-file": "doc"
        case "gear", "settings-gear": "gearshape"
        case "search": "magnifyingglass"
        case "refresh", "sync": "arrow.clockwise"
        case "add", "plus": "plus"
        case "trash": "trash"
        case "check", "pass": "checkmark"
        case "error": "xmark.octagon"
        case "warning": "exclamationmark.triangle"
        case "info": "info.circle"
        case "bug": "ladybug"
        case "play", "debug-start", "run": "play.fill"
        case "terminal": "terminal"
        case "git-branch": "arrow.triangle.branch"
        case "comment", "comment-discussion", "commentary": "bubble.left"
        case "sparkle", "copilot": "sparkles"
        case "package": "shippingbox"
        case "database": "cylinder"
        case "cloud": "cloud"
        case "globe", "remote": "globe"
        case "key", "lock": "lock"
        case "list-unordered", "list-tree": "list.bullet"
        case "symbol-method", "symbol-function": "function"
        case "symbol-class": "cube"
        case "history": "clock.arrow.circlepath"
        case "star", "star-full": "star"
        case "link": "link"
        case "person", "account": "person"
        default: "square.dashed"
        }
    }

    /// Image for an icon the host described (`{kind: "theme", id}` or `{kind: "file", path}`).
    static func image(_ icon: JSONValue?) -> Image {
        guard let icon else { return Image(systemName: "circle.fill") }
        if icon["kind"]?.string == "file", let path = icon["path"]?.string, let image = NSImage(contentsOfFile: path) {
            image.size = NSSize(width: 16, height: 16)
            return Image(nsImage: image)
        }
        return Image(systemName: symbol(icon["id"]?.string))
    }
}

struct ContainerIcon: View {
    let container: HostViewContainer

    var body: some View {
        if let path = container.iconPath, let image = NSImage(contentsOfFile: path) {
            Image(nsImage: Self.template(image))
        } else {
            Image(systemName: CodiconMap.symbol(container.codicon).replacingOccurrences(of: "square.dashed", with: "puzzlepiece.extension"))
        }
    }

    private static func template(_ source: NSImage) -> NSImage {
        let image = (source.copy() as? NSImage) ?? source
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        return image
    }
}

/// An extension's own logo, or a puzzle piece.
struct ExtensionLogo: View {
    let path: String?

    var body: some View {
        if let path, let image = NSImage(contentsOfFile: path) {
            let _ = { image.size = NSSize(width: 16, height: 16) }()
            Image(nsImage: image).resizable().scaledToFit().frame(width: 16, height: 16).clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(systemName: "puzzlepiece.extension")
        }
    }
}

// MARK: - Tree view

struct ExtensionTreeView: View {
    let model: ExtensionTreeModel

    var body: some View {
        let rows = model.rows
        Group {
            if rows.isEmpty {
                Text(model.isLoading ? "Loading…" : "Nothing to show.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        ExtensionTreeRow(row: row, model: model)
                    }
                }
            }
        }
        .task { await model.reload() }
    }
}

private struct ExtensionTreeRow: View {
    let row: ExtensionTreeModel.Row
    let model: ExtensionTreeModel

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: model.expanded.contains(row.node.id) ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 12)
                .opacity(row.node.collapsible ? 1 : 0)
            CodiconMap.image(row.node.icon)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(row.node.label).lineLimit(1)
            if let description = row.node.description {
                Text(description).foregroundStyle(.secondary).font(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(row.depth) * 14 + 6)
        .padding(.vertical, 3)
        .padding(.trailing, 6)
        .contentShape(Rectangle())
        .ulnaHoverHighlight(cornerRadius: 5)
        .help(row.node.tooltip ?? row.node.label)
        .onTapGesture {
            if row.node.collapsible { Task { await model.toggle(row.node) } }
            if row.node.hasCommand { model.invoke(row.node.id) }
        }
    }
}

// MARK: - Sidebar container

struct ExtensionContainerView: View {
    let container: HostViewContainer
    let host: ExtensionHostModel

    var body: some View {
        VStack(spacing: 0) {
            Text(container.title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            if container.views.count == 1, let only = container.views.first {
                content(for: only)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(container.views) { view in
                            DisclosureGroup {
                                content(for: view).frame(minHeight: view.type == "webview" ? 320 : 0)
                            } label: {
                                Text(view.name.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func content(for view: HostView) -> some View {
        if view.type == "webview" {
            ResolvedWebview(viewType: view.id, host: host)
        } else {
            ScrollView { ExtensionTreeView(model: host.tree(for: view.id)) }
        }
    }
}

private struct ResolvedWebview: View {
    let viewType: String
    let host: ExtensionHostModel

    var body: some View {
        Group {
            if let controller = host.webviews["view:\(viewType)"] {
                WebviewHostView(controller: controller)
                    .onAppear { host.setVisible(controller, true) }
                    .onDisappear { host.setVisible(controller, false) }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: host.state) { await host.resolveView(viewType) }
    }
}

// MARK: - Editor-area panel

struct WebviewPanelView: View {
    let controller: WebviewController
    let host: ExtensionHostModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.on.rectangle").foregroundStyle(.secondary)
                Text(controller.title).font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Button("Close", systemImage: "xmark") { host.closePanel(controller) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.ulnaIcon(inset: 3))
                    .help("Close panel")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            Divider()
            WebviewHostView(controller: controller)
                .onAppear { host.setVisible(controller, true) }
                .onDisappear { host.setVisible(controller, false) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Toolbar

/// Icons for installed extensions: one per sidebar container, plus a menu with every extension's commands and open panels.
struct ExtensionToolbarItems: ToolbarContent {
    let workspace: WorkspaceModel

    var body: some ToolbarContent {
        let host = workspace.extensionHost
        ToolbarItemGroup(placement: .navigation) {
            ForEach(host.toolbarContainers) { container in
                Button {
                    workspace.openContainer(container)
                } label: {
                    ContainerIcon(container: container)
                }
                .help(container.title)
            }
            ForEach(host.commandOnlyExtensions) { ext in
                Menu {
                    ForEach(host.commands.filter { $0.extensionID == ext.id }.prefix(40)) { command in
                        Button(command.title) { host.run(command.command) }
                    }
                } label: {
                    ExtensionLogo(path: ext.iconPath)
                }
                .help(ext.displayName)
            }
            if !host.extensions.isEmpty {
                Menu {
                    ExtensionMenuContent(workspace: workspace)
                } label: {
                    Label("Extensions", systemImage: "puzzlepiece.extension")
                }
                .help("Installed extensions")
            }
        }
    }
}

private struct ExtensionMenuContent: View {
    let workspace: WorkspaceModel

    var body: some View {
        let host = workspace.extensionHost
        if !host.panels.isEmpty {
            Section("Open Panels") {
                ForEach(host.panels) { panel in
                    Button(panel.title) { host.showPanel(panel) }
                }
            }
        }
        ForEach(host.extensions) { ext in
            let commands = host.commands.filter { $0.extensionID == ext.id }
            Menu(ext.displayName) {
                if commands.isEmpty {
                    Text("No commands")
                } else {
                    ForEach(commands.prefix(40)) { command in
                        Button(command.title) { host.run(command.command) }
                    }
                }
            }
        }
        Divider()
        Button("Manage Extensions…") { workspace.sidebarMode = .extensions }
    }
}
