import QuickLook
import SwiftUI
import UlnaCore

/// Folder tree, VS Code explorer style: right-click for New File / New Folder / Rename / Delete, names are typed
/// inline in the tree. Directory contents load lazily on expand, so huge folders cost nothing until opened.
struct FileTreeView: View {
    @Bindable var workspace: WorkspaceModel
    let root: URL
    @State private var entries: [FileEntry] = []

    var body: some View {
        if workspace.fileFilter.trimmingCharacters(in: .whitespaces).isEmpty {
            tree
        } else {
            FileSearchResults(workspace: workspace)
        }
    }

    private var tree: some View {
        List(selection: $workspace.treeSelection) {
            Section {
                if let edit = workspace.treeEdit, edit.isCreating(in: root) {
                    InlineNameField(edit: edit, workspace: workspace)
                }
                ForEach(entries) { entry in
                    FileNodeView(entry: entry, workspace: workspace)
                }
            } header: {
                HStack {
                    Text(root.lastPathComponent)
                    Spacer()
                    Button("New File or Folder", systemImage: "plus") {
                        workspace.beginCreate(isFolder: nil, in: root)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.ulnaIcon(inset: 3))
                    .help("New file or folder: a name with an extension (or .gitignore, Dockerfile…) makes a file, otherwise a folder")
                    .accessibilityIdentifier("sidebar.newEntry")
                }
            }
        }
        .listStyle(.sidebar)
        .dropDestination(for: URL.self) { urls, _ in
            let done = workspace.drop(urls, into: root)
            if done { Haptics.confirm() }
            return done
        }
        .task(id: workspace.treeGeneration) {
            if entries.isEmpty { entries = FileScanner.children(of: root) }
            else {
                let url = root
                let fresh = await Task.detached(priority: .userInitiated) { FileScanner.children(of: url) }.value
                if fresh != entries { entries = fresh }
            }
        }
        .onChange(of: workspace.treeSelection) { _, url in
            guard let url, !WorkspaceModel.isDirectory(url), FileManager.default.fileExists(atPath: url.path) else { return }
            workspace.open(url)
        }
        .onChange(of: workspace.activeDocumentID) { _, _ in
            if let url = workspace.activeDocument?.url { workspace.treeSelection = url }
        }
        .contextMenu {
            Button("New File…") { workspace.beginCreate(isFolder: false, in: root) }
            Button("New Folder…") { workspace.beginCreate(isFolder: true, in: root) }
            Divider()
            Button("Open in Integrated Terminal") { workspace.terminals.newTerminal(in: root) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([root]) }
            Divider()
            Button("Refresh") { workspace.refreshTree() }
        }
        .onDeleteCommand {
            if workspace.treeEdit == nil, let url = workspace.treeSelection { workspace.requestTrash(url) }
        }
        .onKeyPress(.space) {
            // Space previews the selected row with Quick Look, like Finder.
            guard workspace.treeEdit == nil, let url = workspace.treeSelection else { return .ignored }
            workspace.quickLookURL = url
            return .handled
        }
        .quickLookPreview(Bindable(workspace).quickLookURL)
        .onKeyPress(.return) {
            // Return on a selected row renames it (VS Code on macOS).
            guard workspace.treeEdit == nil, let url = workspace.treeSelection else { return .ignored }
            workspace.beginRename(url)
            return .handled
        }
        .accessibilityIdentifier("sidebar.files")
    }
}

private struct FileNodeView: View {
    let entry: FileEntry
    let workspace: WorkspaceModel
    @State private var isExpanded = false
    @State private var children: [FileEntry]?
    @State private var isHovering = false
    @State private var isDropTarget = false

    var body: some View {
        if entry.isDirectory {
            DisclosureGroup(isExpanded: $isExpanded) {
                if let edit = workspace.treeEdit, edit.isCreating(in: entry.url) {
                    InlineNameField(edit: edit, workspace: workspace)
                }
                ForEach(children ?? []) { child in
                    FileNodeView(entry: child, workspace: workspace)
                }
            } label: {
                HStack(spacing: 4) {
                    label(symbol: isExpanded ? "folder.fill" : "folder") { FolderIconView(isExpanded: isExpanded, isSelected: isSelected, name: entry.name) }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
            }
            .tag(entry.url.standardizedFileURL)
            .draggable(entry.url)
            .dropDestination(for: URL.self) { urls, _ in dropped(urls, into: entry.url) } isTargeted: { targeted(isDropTarget: $0) }
            .listRowBackground(rowBackground)
            .onChange(of: isExpanded) { _, expanded in
                if expanded { children = FileScanner.children(of: entry.url) }
            }
            .onChange(of: workspace.treeGeneration) { _, _ in
                guard isExpanded else { return }
                // Listing a folder touches the disk for every entry: keep that off the main thread.
                let url = entry.url
                Task {
                    let fresh = await Task.detached(priority: .userInitiated) { FileScanner.children(of: url) }.value
                    if fresh != children { children = fresh }
                }
            }
            .onChange(of: workspace.treeEdit) { _, edit in
                // Creating inside a collapsed folder opens it, so the name field is visible.
                if let edit, edit.isCreating(in: entry.url), !isExpanded { isExpanded = true }
            }
            .contextMenu {
                Button("New File…") { workspace.beginCreate(isFolder: false, in: entry.url) }
                Button("New Folder…") { workspace.beginCreate(isFolder: true, in: entry.url) }
                Divider()
                Button("Open in Integrated Terminal") { workspace.terminals.newTerminal(in: entry.url) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                Divider()
                commonMenu
            }
        } else {
            label(symbol: FileIcon.symbol(for: entry.url)) { FileIconView(url: entry.url) }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
                .listRowBackground(rowBackground)
                .tag(entry.url.standardizedFileURL)
                .draggable(entry.url)
                .dropDestination(for: URL.self) { urls, _ in dropped(urls, into: entry.url.deletingLastPathComponent()) }
                .contextMenu {
                    Button("Open") { workspace.open(entry.url) }
                    Button("Quick Look") { workspace.quickLookURL = entry.url }
                    Divider()
                    Button("New File…") { workspace.beginCreate(isFolder: false, in: entry.url.deletingLastPathComponent()) }
                    Button("New Folder…") { workspace.beginCreate(isFolder: true, in: entry.url.deletingLastPathComponent()) }
                    Divider()
                    Button("Open in Integrated Terminal") {
                        workspace.terminals.newTerminal(in: entry.url.deletingLastPathComponent())
                    }
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                    Divider()
                    commonMenu
                }
        }
    }

    private var isSelected: Bool { workspace.treeSelection?.standardizedFileURL == entry.url.standardizedFileURL }

    /// Hover and drop-target tint. A row background spans the row edge to edge, but the system's selection pill is
    /// inset from the sidebar's sides: inset the same, so hover and selection line up.
    @ViewBuilder private var rowBackground: some View {
        if isDropTarget {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.25))
                .padding(.horizontal, Self.selectionInset)
        } else if isHovering, !isSelected {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07))
                .padding(.horizontal, Self.selectionInset)
        }
    }

    /// How far macOS 26 insets a sidebar list's selection pill from each side.
    private static let selectionInset: CGFloat = 10

    @State private var lastNameTap = Date.distantPast

    /// Two quick clicks on the name text rename. Counted by hand from single taps so a click never waits to see
    /// whether a second one is coming (a real double-tap recognizer delays and swallows single clicks in a List).
    private func nameTapped() {
        let now = Date()
        defer { lastNameTap = now }
        guard now.timeIntervalSince(lastNameTap) < NSEvent.doubleClickInterval, workspace.treeEdit == nil else { return }
        lastNameTap = .distantPast
        workspace.beginRename(entry.url)
    }

    private func dropped(_ urls: [URL], into folder: URL) -> Bool {
        isDropTarget = false
        let done = workspace.drop(urls, into: folder)
        if done { Haptics.confirm() }
        return done
    }

    private func targeted(isDropTarget active: Bool) {
        if active != isDropTarget { isDropTarget = active }
    }

    @ViewBuilder private func label(symbol: String, @ViewBuilder icon: () -> some View) -> some View {
        if let edit = workspace.treeEdit, edit.isRenaming(entry.url) {
            InlineNameField(edit: edit, workspace: workspace, symbol: symbol)
        } else {
            Label { Text(entry.name).simultaneousGesture(TapGesture().onEnded { nameTapped() }) } icon: { icon() }
                .accessibilityLabel(entry.isDirectory ? "\(entry.name), folder" : entry.name)
                .accessibilityIdentifier("file.\(entry.name)")
        }
    }

    @ViewBuilder private var commonMenu: some View {
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(entry.url.path, forType: .string)
        }
        Button("Copy Relative Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(workspace.relativePath(entry.url), forType: .string)
        }
        Divider()
        Button("Rename…") { workspace.beginRename(entry.url) }
        Button("Delete", role: .destructive) { workspace.requestTrash(entry.url) }
    }
}

/// The inline name box for New File / New Folder / Rename. Return commits, Esc cancels, clicking away commits
/// a valid name (as VS Code does). Problems are shown under the field as you type.
private struct InlineNameField: View {
    let edit: TreeEdit
    let workspace: WorkspaceModel
    var symbol: String?
    @State private var text = ""
    @State private var selection: TextSelection?
    @State private var isDone = false
    @FocusState private var isFocused: Bool

    private var problem: String? { workspace.problem(with: text, for: edit) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                TextField("Name", text: $text, selection: $selection)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(problem == nil ? Color.accentColor : Color.red, lineWidth: 1)
                    }
                    .onSubmit(commit)
                    .onExitCommand(perform: cancel)
                    .accessibilityIdentifier("explorer.nameField")
            }
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(0.85), in: .rect(cornerRadius: 4))
                    .padding(.leading, 22)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: start)
        .onChange(of: isFocused) { _, focused in
            NSLog("DBG focus=%d", focused ? 1 : 0)
            if !focused { finishOnBlur() }
        }
    }

    private var icon: String {
        if let symbol { return symbol }
        if case .create(_, let isFolder) = edit, isFolder ?? !FileOperations.looksLikeFile(text) { return "folder" }
        return FileIcon.symbol(for: URL(fileURLWithPath: text.isEmpty ? "untitled" : text))
    }

    private func start() {
        if case .rename(let url) = edit {
            let name = url.lastPathComponent
            text = name
            // Select the base name, not the extension, like VS Code.
            let dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 } ?? name.endIndex
            Task { @MainActor in
                isFocused = true
                // Focusing selects everything; narrow it once AppKit has done that.
                try? await Task.sleep(for: .milliseconds(60))
                if text == name { selection = TextSelection(range: name.startIndex..<dot) }
            }
        } else {
            Task { @MainActor in isFocused = true }
        }
    }

    private func commit() {
        NSLog("DBG commit text=%@ isDone=%d editMatch=%d problem=%@", text, isDone ? 1 : 0, workspace.treeEdit == edit ? 1 : 0, problem ?? "nil")
        guard !isDone, workspace.treeEdit == edit else { return }
        if problem != nil, !text.trimmingCharacters(in: .whitespaces).isEmpty { return }
        isDone = workspace.commitTreeEdit(text)
    }

    private func cancel() {
        guard !isDone else { return }
        isDone = true
        if workspace.treeEdit == edit { workspace.cancelTreeEdit() }
    }

    private func finishOnBlur() {
        guard !isDone, workspace.treeEdit == edit else { return }
        if problem == nil { commit() } else { cancel() }
        if !isDone { cancel() }
    }
}

/// Flat, fuzzy-matched file list shown in the sidebar while the search field has text.
private struct FileSearchResults: View {
    @Bindable var workspace: WorkspaceModel
    @State private var results: [Hit] = []

    struct Hit: Identifiable, Sendable {
        let url: URL
        let relative: String
        var id: URL { url }
    }

    var body: some View {
        List {
            if results.isEmpty {
                Text("No matching files").foregroundStyle(.secondary)
            }
            ForEach(results) { hit in
                Button {
                    workspace.open(hit.url)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(hit.url.lastPathComponent)
                            let folder = (hit.relative as NSString).deletingLastPathComponent
                            if !folder.isEmpty {
                                Text(folder).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: { FileIconView(url: hit.url) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.ulnaHover)
            }
        }
        .listStyle(.sidebar)
        .task(id: workspace.fileFilter) {
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let pattern = workspace.fileFilter.trimmingCharacters(in: .whitespaces)
            let files = workspace.fileIndex
            let rootPath = (workspace.rootURL?.standardizedFileURL.path ?? "") + "/"
            let hits = await Task.detached(priority: .userInitiated) {
                var scored: [(Int, Hit)] = []
                for url in files {
                    if Task.isCancelled { return [Hit]() }
                    let path = url.standardizedFileURL.path
                    let relative = path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : path
                    guard let score = FuzzyMatcher.scorePath(pattern: pattern, relativePath: relative) else { continue }
                    scored.append((score, Hit(url: url, relative: relative)))
                }
                scored.sort { $0.0 == $1.0 ? $0.1.relative.count < $1.1.relative.count : $0.0 > $1.0 }
                return scored.prefix(100).map(\.1)
            }.value
            guard !Task.isCancelled else { return }
            results = hits
        }
        .accessibilityIdentifier("sidebar.search.results")
    }
}
