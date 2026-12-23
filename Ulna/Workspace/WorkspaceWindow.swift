import SwiftTerm
import SwiftUI
import UlnaCore

/// One IDE window.
struct WorkspaceWindow: View {
    @State private var workspace = WorkspaceModel()
    @SceneStorage("workspace.rootPath") private var rootPath = ""
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @FocusState private var fileSearchFocused: Bool
    @Bindable private var account = GitHubAccountModel.shared
    @AppStorage(Preferences.Key.breadcrumbs) private var showBreadcrumbs = true

    private let statusBarInset: CGFloat = 36

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 420)
        } detail: {
            detail
        }
        .navigationTitle(workspace.title)
        .navigationSubtitle(workspace.activeDocument.map { workspace.relativePath($0.url) } ?? "")
        .toolbar { toolbar }
        .overlay(alignment: .top) { palette }
        .focusedSceneValue(\.workspace, workspace)
        .onAppear(perform: restore)
        .task { await account.bootstrap() }
        .sheet(isPresented: $account.showSignIn) { GitHubSignInSheet(account: account) }
        .sheet(isPresented: $workspace.showRepositories) { GitHubRepositoriesSheet(workspace: workspace, account: account) }
        .onDisappear { workspace.shutdown() }
        .onChange(of: workspace.terminals.isVisible) { _, visible in
            // Hiding the panel while typing in it: give the keyboard back to the editor.
            if !visible, NSApp.keyWindow?.firstResponder is TerminalView,
               let textView = workspace.activeDocument?.editor.textView {
                textView.window?.makeFirstResponder(textView)
            }
        }
        .onChange(of: workspace.rootURL) { _, url in rootPath = url?.path ?? "" }
        .onChange(of: workspace.activeDocument?.id) { _, _ in workspace.extensionHost.editorState(workspace.activeDocument) }
        .modifier(GutterAndSessionObservers(workspace: workspace))
        .onChange(of: workspace.activeDocument?.cursor) { _, _ in workspace.extensionHost.editorState(workspace.activeDocument) }
        .onChange(of: workspace.activeDocument?.selectionSpan) { _, _ in workspace.extensionHost.editorState(workspace.activeDocument) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workspace.checkExternalChanges()
            Task { await workspace.git.refresh() }
        }
        .alert(item: $workspace.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message))
        }
        .modifier(CloseConfirmation(workspace: workspace))
        .modifier(TrashConfirmation(workspace: workspace))
        .sheet(item: Binding(
            get: { workspace.runner.problem.map(IdentifiedProblem.init) },
            set: { workspace.runner.problem = $0?.problem }
        )) { item in
            ToolchainProblemSheet(
                problem: item.problem, hasHomebrew: workspace.runner.hasHomebrew,
                onRunInTerminal: { command in
                    workspace.runner.runFix(command, terminals: workspace.terminals, directory: workspace.rootURL)
                },
                onDismiss: { workspace.runner.problem = nil }
            )
        }
        .sheet(item: Binding(
            get: { workspace.extensionHost.prompt },
            set: { if $0 == nil { workspace.extensionHost.answer(.null) } }
        )) { prompt in
            HostPromptSheet(prompt: prompt, host: workspace.extensionHost)
        }
        .frame(minWidth: 720, minHeight: 440)
    }

    // MARK: - Columns

    private var sidebar: some View {
        Group {
            switch workspace.sidebarMode {
            case .files: filesSidebar
            case .search: SearchSidebarView(workspace: workspace, model: workspace.search)
            case .git: GitSidebarView(workspace: workspace, git: workspace.git)
            case .testing: TestingSidebarView(workspace: workspace, model: workspace.testing)
            case .extensions: ExtensionsSidebarView(model: ExtensionsModel.shared, workspace: workspace)
            case .debug: DebugSidebarView(workspace: workspace, host: workspace.extensionHost)
            case .container:
                if let container = workspace.extensionHost.containers.first(where: { $0.id == workspace.containerID }) ?? workspace.extensionHost.toolbarContainers.first {
                    ExtensionContainerView(container: container, host: workspace.extensionHost).id(container.id)
                } else {
                    ContentUnavailableView("Not Available", systemImage: "puzzlepiece.extension", description: Text("This extension view isn’t available right now."))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                SidebarModeBar(workspace: workspace)
                GitHubProfileRow(workspace: workspace, account: account)
            }
        }
        .onChange(of: workspace.sidebarMode) { _, mode in
            columnVisibility = .all
            if mode == .git { Task { await workspace.git.refresh(includeGitHub: true) } }
        }
    }

    @ViewBuilder private var filesSidebar: some View {
        if let root = workspace.rootURL {
            FileTreeView(workspace: workspace, root: root)
                .id(root)
                .searchable(text: $workspace.fileFilter, placement: .sidebar, prompt: "Search files")
                .searchFocused($fileSearchFocused)
                .onChange(of: workspace.fileSearchFocusToken) { _, _ in
                    columnVisibility = .all
                    fileSearchFocused = true
                }
        } else {
            ContentUnavailableView("No Folder", systemImage: "folder", description: Text("Open a folder to see its files."))
        }
    }

    private var detail: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                editorArea
                    .frame(maxHeight: .infinity)
                if workspace.showProblems {
                    ProblemsPanel(workspace: workspace)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if workspace.terminals.isVisible {
                    TerminalPanel(
                        model: workspace.terminals, maxHeight: max(proxy.size.height - 160, 120),
                        directory: workspace.rootURL
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: workspace.terminals.isVisible)
            .animation(.snappy(duration: 0.2), value: workspace.showProblems)
        }
        .overlay(alignment: .top) {
            if workspace.debug.state.isActive {
                DebugToolbar(workspace: workspace, debug: workspace.debug)
                    .padding(.top, workspace.documents.isEmpty ? 8 : 40)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: workspace.debug.state.isActive)
        .overlay(alignment: .topTrailing) {
            ToastStack(center: workspace.toasts) { location in
                workspace.reveal(location.file, at: TextPosition(line: location.line - 1, character: (location.column ?? 1) - 1))
            }
        }
        .siriEditorContext(workspace: workspace, document: workspace.activeDocument)
    }

    @ViewBuilder private var editorArea: some View {
        if let panel = workspace.extensionHost.activePanel {
            WebviewPanelView(controller: panel, host: workspace.extensionHost).id(panel.id)
        } else if let item = workspace.extensionDetail {
            ExtensionDetailView(item: item, model: ExtensionsModel.shared) { workspace.extensionDetail = nil }
                .id(item.id)
        } else if workspace.rootURL == nil && workspace.documents.isEmpty {
            WelcomeView(workspace: workspace)
        } else {
            VStack(spacing: 0) {
                if !workspace.documents.isEmpty {
                    TabBar(workspace: workspace)
                }
                if let request = workspace.gitDiff {
                    GitDiffView(workspace: workspace, request: request).id(request.id)
                } else if let panes = workspace.splitPanes, let active = workspace.activeDocument {
                    HStack(spacing: 0) {
                        EditorPane(workspace: workspace, document: panes.left, showBreadcrumbs: showBreadcrumbs,
                                   bottomInset: statusBarInset, isActive: panes.left.id == active.id)
                            .id(panes.left.id)
                        Divider()
                        EditorPane(workspace: workspace, document: panes.right, showBreadcrumbs: showBreadcrumbs,
                                   bottomInset: statusBarInset, isActive: panes.right.id == active.id)
                            .id(panes.right.id)
                    }
                    .overlay(alignment: .bottom) { StatusBar(document: active, workspace: workspace) }
                } else if let document = workspace.activeDocument {
                    EditorPane(workspace: workspace, document: document, showBreadcrumbs: showBreadcrumbs,
                               bottomInset: statusBarInset, isActive: true)
                        .overlay(alignment: .bottom) { StatusBar(document: document, workspace: workspace) }
                        .id(document.id)
                } else {
                    EmptyEditorView()
                }
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ExtensionToolbarItems(workspace: workspace)
        if let document = workspace.activeDocument, document.isPreviewable {
            ToolbarItem(placement: .primaryAction) {
                Picker("View", selection: Bindable(document).viewMode) {
                    ForEach(DocumentViewMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Show code or rendered preview (⇧⌘V)")
                .accessibilityIdentifier("toolbar.viewMode")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            RunButton(workspace: workspace)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            FindToolbarItem(workspace: workspace)
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("Open Folder", systemImage: "folder.badge.plus") { FolderPicker.present(for: workspace) }
                .help("Open Folder (⌘O)")
        }
        if ServerInstaller.shared.activity != nil {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { ServerInstallBell(installer: ServerInstaller.shared) }
        }
        if UpdaterModel.shared.hasPendingUpdate {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { UpdateBell(updater: UpdaterModel.shared) }
        }
    }

    @ViewBuilder private var palette: some View {
        if let mode = workspace.palette {
            ZStack(alignment: .top) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { workspace.palette = nil }
                CommandPalette(workspace: workspace, initialMode: mode)
                    .id(mode)
                    .padding(.top, 12)
            }
            .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
        }
    }

    private func restore() {
        // UI tests and scripts: `-UlnaOpenFolder /path` and `-UlnaOpenFile /path`.
        let defaults = UserDefaults.standard
        if let mode = defaults.string(forKey: "UlnaSidebarMode").flatMap(SidebarMode.init(rawValue:)) { workspace.sidebarMode = mode }
        if defaults.bool(forKey: "UlnaShowRepos") { workspace.showRepositories = true }
        if let forced = defaults.string(forKey: "UlnaOpenFolder") {
            workspace.openFolder(URL(fileURLWithPath: forced))
            if let file = defaults.string(forKey: "UlnaOpenFile") { workspace.open(URL(fileURLWithPath: file)) }
            return
        }
        if workspace.rootURL == nil, StartupLauncher.takePending(into: workspace) { return }
        if workspace.rootURL == nil, !rootPath.isEmpty, FileManager.default.fileExists(atPath: rootPath) {
            workspace.openFolder(URL(fileURLWithPath: rootPath))
        }
    }
}

/// Keeps gutter change markers and the saved session in step with the workspace.
private struct GutterAndSessionObservers: ViewModifier {
    let workspace: WorkspaceModel

    func body(content: Content) -> some View {
        content
            .onChange(of: workspace.activeDocument?.id) { _, _ in
                workspace.refreshGutters(fetchBase: false)
                workspace.updateBlame()
                workspace.updateInlayHints()
                workspace.updateSymbols()
                workspace.updateCodeLenses()
                workspace.scheduleSessionSave()
            }
            .onChange(of: workspace.git.revision) { _, _ in
                workspace.refreshGutters()
                workspace.updateBlame()
            }
            .onChange(of: workspace.activeDocument?.cursor.line) { _, _ in workspace.updateBlame() }
            .onChange(of: workspace.activeDocument?.version) { _, _ in
                workspace.updateBlame()
                workspace.updateInlayHints()
                workspace.updateSymbols()
                workspace.updateCodeLenses()
            }
            .onChange(of: workspace.extensionHost.codeLensRevision) { _, _ in workspace.updateCodeLenses() }
            .onChange(of: workspace.extensionHost.state) { _, new in
                // A host that just started (or restarted) doesn't know which editor is showing.
                if new == .running { workspace.extensionHost.editorState(workspace.activeDocument) }
                workspace.updateCodeLenses()
            }
            .onChange(of: workspace.git.availability) { _, _ in workspace.refreshGutters() }
            .onChange(of: workspace.sidebarMode) { _, _ in workspace.scheduleSessionSave() }
    }
}

/// "Do you want to save?" when closing a dirty tab.
private struct CloseConfirmation: ViewModifier {
    @Bindable var workspace: WorkspaceModel

    func body(content: Content) -> some View {
        content.alert(
            "Do you want to save the changes you made to “\(workspace.pendingClose?.name ?? "")”?",
            isPresented: Binding(
                get: { workspace.pendingClose != nil },
                set: { if !$0 { workspace.pendingClose = nil } }
            ),
            presenting: workspace.pendingClose
        ) { document in
            Button("Save") {
                if workspace.save(document) { workspace.close(document) }
            }
            .keyboardShortcut(.defaultAction)
            Button("Don’t Save", role: .destructive) { workspace.close(document) }
            Button("Cancel", role: .cancel) { workspace.pendingClose = nil }
        } message: { _ in
            Text("Your changes will be lost if you don’t save them.")
        }
    }
}

/// "Move to Trash?" from the explorer.
private struct TrashConfirmation: ViewModifier {
    @Bindable var workspace: WorkspaceModel

    func body(content: Content) -> some View {
        content.alert(
            "Are you sure you want to delete “\(workspace.pendingTrash?.lastPathComponent ?? "")”?",
            isPresented: Binding(
                get: { workspace.pendingTrash != nil },
                set: { if !$0 { workspace.pendingTrash = nil } }
            ),
            presenting: workspace.pendingTrash
        ) { url in
            Button("Move to Trash", role: .destructive) { workspace.trash(url) }
                .keyboardShortcut(.defaultAction)
            Button("Cancel", role: .cancel) { workspace.pendingTrash = nil }
        } message: { url in
            let dirty = workspace.dirtyDocuments(under: url).count
            if dirty > 0 {
                let files = dirty == 1 ? "1 open file has" : "\(dirty) open files have"
                Text("You can restore it from the Trash. \(files) unsaved changes that will be lost.")
            } else {
                Text("You can restore it from the Trash.")
            }
        }
    }
}



/// The toolbar's magnifier, which expands in place into the find field. Its own view so it observes the find state.
private struct FindToolbarItem: View {
    let workspace: WorkspaceModel

    var body: some View {
        if workspace.find.isVisible, workspace.activeDocument?.viewMode == .code {
            FindBar(workspace: workspace)
        } else {
            Button("Find in File", systemImage: "magnifyingglass") { workspace.showFind() }
                .help("Find in File (\(ShortcutStore.display(.findInFile)))")
                .disabled(workspace.activeDocument == nil)
        }
    }
}

/// One editor: breadcrumbs over the code (or its preview). Twice, side by side, when the editor is split.
private struct EditorPane: View {
    let workspace: WorkspaceModel
    let document: EditorDocument
    let showBreadcrumbs: Bool
    let bottomInset: CGFloat
    let isActive: Bool
    @AppStorage(Preferences.Key.stickyScroll) private var stickyScroll = true

    var body: some View {
        VStack(spacing: 0) {
            if showBreadcrumbs, document.viewMode == .code {
                BreadcrumbBar(workspace: workspace, document: document).id(document.id)
            }
            if document.isPreviewable, document.viewMode == .preview {
                PreviewView(document: document, bottomInset: bottomInset)
            } else {
                EditorHost(
                    document: document, bottomInset: bottomInset,
                    diagnostics: workspace.diagnostics(for: document),
                    decorations: workspace.extensionHost.decorations(for: document.url), takesFocus: isActive
                )
                .overlay(alignment: .top) {
                    if stickyScroll { StickyScrollHeader(document: document) }
                }
            }
        }
        .overlay(alignment: .top) {
            // The pane where typing goes is marked with a thin accent line while split.
            if workspace.isSplit && isActive {
                Rectangle().fill(Color.accentColor.opacity(0.7)).frame(height: 2).allowsHitTesting(false)
            }
        }
    }
}
