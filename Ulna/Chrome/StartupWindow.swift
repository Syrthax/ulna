import AppKit
import SwiftUI
import UlnaCore

/// What the startup window asks a workspace window to open. An empty window takes it directly; otherwise a new
/// window is created and picks it up from `pending` when it appears.
@MainActor
enum StartupLauncher {
    struct Request {
        var folder: URL
        var file: URL?
        var showRepositories = false
    }

    private(set) static var pending: [Request] = []
    /// SwiftUI's window opener, kept by the first window that appears, for opens that come from outside a view
    /// (Spotlight, Handoff).
    static var opener: OpenWindowAction?

    static func open(_ request: Request, openWindow: OpenWindowAction) {
        if let empty = WorkspaceRegistry.shared.all.first(where: { $0.rootURL == nil }) {
            apply(request, to: empty)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            pending.append(request)
            openWindow(id: "workspace")
        }
    }

    /// Called by an empty workspace window as it appears.
    static func takePending(into workspace: WorkspaceModel) -> Bool {
        guard !pending.isEmpty else { return false }
        apply(pending.removeFirst(), to: workspace)
        return true
    }

    private static func apply(_ request: Request, to workspace: WorkspaceModel) {
        workspace.openFolder(request.folder)
        if let file = request.file { workspace.open(file) }
        if request.showRepositories { workspace.showRepositories = true }
    }

    /// Open a folder or a single file (its folder is opened around it).
    static func chooseAndOpen(openWindow: OpenWindowAction, onOpened: @escaping () -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder or file to open in Ulna"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let request = isDirectory.boolValue
            ? Request(folder: url)
            : Request(folder: url.deletingLastPathComponent(), file: url)
        open(request, openWindow: openWindow)
        onOpened()
    }

    static func createFolder(openWindow: OpenWindowAction, onOpened: @escaping () -> Void) {
        let panel = NSSavePanel()
        panel.title = "New Project"
        panel.message = "Name the new project folder"
        panel.prompt = "Create"
        panel.nameFieldStringValue = "Untitled"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        open(Request(folder: url), openWindow: openWindow)
        onOpened()
    }
}

/// Xcode-style start window: app icon, Open / Clone / New Project, and the recent projects.
struct StartupView: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var recents = RecentFolders.all
    @State private var showClone = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button { close() } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help("Close")
                .accessibilityIdentifier("startup.close")
                Spacer()
            }
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            VStack(spacing: 2) {
                Text("Ulna").font(.title.weight(.bold))
                Text("Version \(version)").foregroundStyle(.secondary)
            }
            actions
            recentList
        }
        .padding(20)
        .frame(width: 460, height: 560)
        .containerBackground(.regularMaterial, for: .window)
        .background(HideWindowButtons())
        .sheet(isPresented: $showClone) {
            CloneSheet { folder in
                StartupLauncher.open(.init(folder: folder), openWindow: openWindow)
                close()
            }
        }
        .task {
            StartupLauncher.opener = openWindow
            // Scripts and UI tests: `-UlnaOpenFolder /path [-UlnaOpenFile /path]` goes straight to a workspace.
            if let forced = UserDefaults.standard.string(forKey: "UlnaOpenFolder"),
               !WorkspaceRegistry.shared.all.contains(where: { $0.rootURL != nil }) {
                let file = UserDefaults.standard.string(forKey: "UlnaOpenFile").map { URL(fileURLWithPath: $0) }
                StartupLauncher.open(.init(folder: URL(fileURLWithPath: forced), file: file), openWindow: openWindow)
                close()
                return
            }
            // macOS may have restored workspace windows alongside this one; then there is nothing to start.
            try? await Task.sleep(for: .milliseconds(700))
            if WorkspaceRegistry.shared.all.contains(where: { $0.rootURL != nil }) { close() }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            actionButton("Open…", id: "startup.open") {
                StartupLauncher.chooseAndOpen(openWindow: openWindow, onOpened: close)
            }
            Menu {
                Button("Clone from URL…") { showClone = true }
                Button("Browse GitHub…") {
                    StartupLauncher.open(.init(folder: FileManager.default.homeDirectoryForCurrentUser, showRepositories: true),
                                         openWindow: openWindow)
                    close()
                }
            } label: {
                Text("Clone…").frame(maxWidth: .infinity)
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
            .accessibilityIdentifier("startup.clone")
            actionButton("New Project…", id: "startup.new") {
                StartupLauncher.createFolder(openWindow: openWindow, onOpened: close)
            }
        }
    }

    private func actionButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
            .accessibilityIdentifier(id)
    }

    @ViewBuilder private var recentList: some View {
        Group {
            if recents.isEmpty {
                Text("No Recent Projects").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(recents, id: \.self) { url in
                            Button {
                                StartupLauncher.open(.init(folder: url), openWindow: openWindow)
                                close()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable().frame(width: 28, height: 28)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(url.lastPathComponent).fontWeight(.medium)
                                        Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                            .font(.caption).foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.ulnaIcon(inset: 0, cornerRadius: 10))
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 18))
    }

    private func close() { dismissWindow(id: "startup") }
}

/// Clone a repository by URL with `git clone`.
private struct CloneSheet: View {
    let onCloned: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var parent = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "github.cloneParent")
        ?? FileManager.default.homeDirectoryForCurrentUser.path)
    @State private var cloning = false
    @State private var error: String?

    private var name: String {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        var last = trimmed.split(whereSeparator: { "/:".contains($0) }).last.map(String.init) ?? ""
        if last.hasSuffix(".git") { last.removeLast(4) }
        return last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Clone Repository").font(.title3.weight(.semibold))
            TextField("Repository URL", text: $urlText, prompt: Text("https://github.com/owner/name.git"))
                .textFieldStyle(.roundedBorder)
                .onSubmit(clone)
            LabeledContent("Clone into") {
                HStack {
                    Text((parent.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    Button("Choose…", action: choose)
                }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if cloning { ProgressView().controlSize(.small); Text("Cloning…").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(cloning)
                Button("Clone", action: clone)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(cloning || name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = parent
        if panel.runModal() == .OK, let url = panel.url { parent = url }
    }

    private func clone() {
        guard !cloning, !name.isEmpty else { return }
        let source = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = parent.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: target.path) else {
            error = "“\(name)” already exists in \(parent.lastPathComponent). Choose another folder."
            return
        }
        error = nil
        cloning = true
        let destination = parent
        Task {
            var environment = ProcessInfo.processInfo.environment
            environment["GIT_TERMINAL_PROMPT"] = "0"
            let result = await ProcessRunner.run(
                URL(fileURLWithPath: "/usr/bin/git"), arguments: ["clone", "--", source, target.path],
                directory: destination, environment: environment, timeout: 1800
            )
            cloning = false
            guard let result else { error = "Couldn’t run git."; return }
            guard result.succeeded else {
                let text = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
                error = text.isEmpty ? "The clone failed." : text
                return
            }
            UserDefaults.standard.set(destination.path, forKey: "github.cloneParent")
            dismiss()
            onCloned(target)
        }
    }
}

/// The start window has its own close button, so the red/yellow/green buttons are hidden.
private struct HideWindowButtons: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { Self.hide(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { Self.hide(view.window) }

    private static func hide(_ window: NSWindow?) {
        guard let window else { return }
        for kind: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = true
        }
    }
}
