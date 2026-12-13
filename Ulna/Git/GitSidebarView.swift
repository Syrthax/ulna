import SwiftUI
import UlnaCore

/// Source control: branch and sync, commit box, changes, GitHub pull requests and issues, history.
struct GitSidebarView: View {
    let workspace: WorkspaceModel
    @Bindable var git: GitModel
    @State private var expanded: Set<String> = ["staged", "changes", "pulls"]
    @State private var pendingDiscard: [GitChange] = []
    @State private var newBranchName = ""
    @State private var showNewBranch = false

    var body: some View {
        Group {
            switch git.availability {
            case .noFolder:
                ContentUnavailableView("No Folder", systemImage: "folder", description: Text("Open a folder to use source control."))
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .noGit:
                ContentUnavailableView(
                    "Git Not Found", systemImage: "exclamationmark.triangle",
                    description: Text("Install the Xcode Command Line Tools (xcode-select --install) or Homebrew git.")
                )
            case .notRepository:
                notRepository
            case .ready:
                content
            }
        }
        .task(id: git.availability) {
            // External commits (terminal, other tools) don't touch watched files, so poll lightly while visible.
            guard git.availability == .ready else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                // Nothing to show to anyone while the app is in the background; becoming active refreshes anyway.
                if !Task.isCancelled, NSApplication.shared.isActive { await git.refresh() }
            }
        }
        .confirmationDialog(
            pendingDiscard.count == 1 ? "Discard changes to “\(pendingDiscard[0].path)”?" : "Discard \(pendingDiscard.count) changes?",
            isPresented: Binding(get: { !pendingDiscard.isEmpty }, set: { if !$0 { pendingDiscard = [] } }),
            titleVisibility: .visible
        ) {
            Button("Discard Changes", role: .destructive) {
                git.discard(pendingDiscard)
                pendingDiscard = []
            }
            Button("Cancel", role: .cancel) { pendingDiscard = [] }
        } message: {
            Text("Edits to tracked files are lost for good. Untracked files move to the Trash.")
        }
        .alert("New Branch", isPresented: $showNewBranch) {
            TextField("Branch name", text: $newBranchName)
            Button("Create") {
                let name = newBranchName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { git.createBranch(name) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates the branch from the current commit and switches to it.")
        }
    }

    private var notRepository: some View {
        ContentUnavailableView {
            Label("Not a Git Repository", systemImage: "arrow.triangle.branch")
        } description: {
            Text("This folder isn’t tracked by Git yet.")
        } actions: {
            Button("Initialize Repository") { git.initializeRepository() }
                .buttonStyle(.borderedProminent)
                .ulnaHoverLift()
                .disabled(git.busy != nil)
        }
    }

    private var content: some View {
        List {
            Section { header }
            Section { commitBox }
            if !git.status.conflicts.isEmpty {
                changeSection("Merge Conflicts", key: "conflicts", changes: git.status.conflicts, staged: false)
            }
            changeSection("Staged Changes", key: "staged", changes: git.status.staged, staged: true)
            changeSection("Changes", key: "changes", changes: git.status.unstaged, staged: false)
            if git.status.changes.isEmpty {
                Section {
                    Label("Working tree clean", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            GitHubSection(git: git, expanded: $expanded)
            historySections
        }
        .listStyle(.sidebar)
        .contextMenu {
            Button("Refresh") { Task { await git.refresh(includeGitHub: true) } }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                branchMenu
                Spacer(minLength: 0)
                if git.busy != nil { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await git.refresh(includeGitHub: true) } }
                    .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Refresh")
            }
            HStack(spacing: 6) {
                syncButton("Pull", symbol: "arrow.down", count: git.status.behind, help: "Pull (fast-forward only)") { git.pull() }
                    .disabled(!git.hasUpstream)
                syncButton("Push", symbol: "arrow.up", count: git.status.ahead, help: git.hasUpstream ? "Push" : "Publish branch to origin") {
                    git.push()
                }
                syncButton("Fetch", symbol: "arrow.triangle.2.circlepath", count: 0, help: "Fetch from all remotes") { git.fetch() }
            }
            .disabled(git.busy != nil)
            if let busy = git.busy {
                Text(busy).font(.caption).foregroundStyle(.secondary)
            } else if let upstream = git.status.upstream {
                Text("Tracking \(upstream)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else if !git.status.isDetached {
                Text("Not published to a remote").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var branchMenu: some View {
        Menu {
            ForEach(git.branches) { branch in
                Button {
                    if !branch.isCurrent { git.switchBranch(branch.name) }
                } label: {
                    if branch.isCurrent { Label(branch.name, systemImage: "checkmark") } else { Text(branch.name) }
                }
            }
            Divider()
            Button("New Branch…", systemImage: "plus") {
                newBranchName = ""
                showNewBranch = true
            }
            Button("Stash Changes", systemImage: "tray.and.arrow.down") { git.stash() }
                .disabled(git.status.changes.isEmpty)
        } label: {
            Label(branchTitle, systemImage: "arrow.triangle.branch")
                .font(.headline)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Switch branch")
        .accessibilityIdentifier("git.branch")
    }

    private var branchTitle: String {
        if let branch = git.status.branch { return branch }
        return git.status.commit.map { "Detached at \($0.prefix(7))" } ?? "No commits yet"
    }

    private func syncButton(
        _ title: String, symbol: String, count: Int, help: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                Text(title)
                if count > 0 { Text("\(count)").monospacedDigit() }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .ulnaHoverLift()
        .controlSize(.small)
        .help(help)
        .accessibilityLabel(title)
    }

    // MARK: - Commit

    private var commitBox: some View {
        VStack(spacing: 8) {
            TextField("Message", text: $git.commitMessage, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("git.commitMessage")
            Button {
                git.commit()
            } label: {
                Label("Commit", systemImage: "checkmark").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .ulnaHoverLift()
            .disabled(git.busy != nil || git.status.staged.isEmpty
                      || git.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help(git.status.staged.isEmpty ? "Stage changes to commit them" : "Commit staged changes")
            .accessibilityIdentifier("git.commit")
        }
    }

    // MARK: - Changes

    @ViewBuilder
    private func changeSection(_ title: String, key: String, changes: [GitChange], staged: Bool) -> some View {
        if !changes.isEmpty {
            Section(isExpanded: binding(for: key)) {
                ForEach(changes) { change in
                    ChangeRow(git: git, workspace: workspace, change: change, staged: staged) { pendingDiscard = [change] }
                }
            } header: {
                HStack {
                    Text("\(title) · \(changes.count)")
                    Spacer()
                    if key == "conflicts" {
                        if git.merging {
                            Button("Abort Merge", systemImage: "xmark.circle") { git.abortMerge() }
                                .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Abort the merge")
                        }
                    } else if key == "staged" {
                        Button("Unstage All", systemImage: "minus") { git.unstageAll() }
                            .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Unstage all changes")
                    } else if key == "changes" {
                        Button("Discard All", systemImage: "arrow.uturn.backward") { pendingDiscard = changes }
                            .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Discard all changes")
                        Button("Stage All", systemImage: "plus") { git.stageAll() }
                            .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Stage all changes")
                    }
                }
            }
        }
    }

    private func binding(for key: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(key) },
            set: { if $0 { expanded.insert(key) } else { expanded.remove(key) } }
        )
    }

    // MARK: - History

    @ViewBuilder private var historySections: some View {
        if !git.stashes.isEmpty {
            Section("Stashes · \(git.stashes.count)", isExpanded: binding(for: "stashes")) {
                ForEach(git.stashes) { stash in
                    Label(stash.message, systemImage: "tray.full").lineLimit(1)
                        .contextMenu { Button("Apply and Drop") { git.popStash(stash) } }
                        .help(stash.ref)
                }
            }
        }
        if !git.commits.isEmpty {
            Section("Recent Commits", isExpanded: binding(for: "commits")) {
                ForEach(git.commits) { commit in CommitRow(commit: commit, git: git) }
            }
        }
    }
}

/// One changed file: icon, name, folder, status letter, and hover actions.
private struct ChangeRow: View {
    let git: GitModel
    let workspace: WorkspaceModel
    let change: GitChange
    let staged: Bool
    let onDiscard: () -> Void
    @State private var hovering = false

    private var kind: GitChangeKind? { staged ? change.index : change.worktree }
    private var url: URL? { git.repoRoot?.appendingPathComponent(change.path) }
    private var name: String { (change.path as NSString).lastPathComponent }
    private var folder: String { (change.path as NSString).deletingLastPathComponent }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 6) {
                    Text(name)
                        .strikethrough(kind == .deleted)
                        .lineLimit(1)
                    if !folder.isEmpty {
                        Text(folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.ulnaHover)
            if hovering {
                if staged {
                    iconButton("Unstage", "minus") { git.unstage([change]) }
                } else {
                    if !change.isConflicted { iconButton("Discard", "arrow.uturn.backward", action: onDiscard) }
                    iconButton("Stage", "plus") { git.stage([change]) }
                }
            }
            Text(kind?.letter ?? "")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .frame(width: 14)
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(spokenKind)\(folder.isEmpty ? "" : ", in \(folder)")")
        .accessibilityAction(named: staged ? "Unstage" : "Stage") { if staged { git.unstage([change]) } else { git.stage([change]) } }
        .accessibilityAction(named: "Open Changes") { open() }
        .contextMenu {
            if staged {
                Button("Unstage") { git.unstage([change]) }
            } else {
                Button("Stage") { git.stage([change]) }
                if !change.isConflicted { Button("Discard Changes…", role: .destructive, action: onDiscard) }
            }
            if change.isConflicted {
                Divider()
                Button("Accept Ours (This File)") { git.resolve(change, takingOurs: true) }
                Button("Accept Theirs (This File)") { git.resolve(change, takingOurs: false) }
            }
            Divider()
            if !change.isConflicted { Button("Open Changes") { open() } }
            Button("Open File") { openFile() }.disabled(kind == .deleted)
            Button("Reveal in Finder") {
                if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(change.path, forType: .string)
            }
        }
        .help(change.originalPath.map { "\($0) → \(change.path)" } ?? change.path)
    }

    private func iconButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 1, cornerRadius: 4)).help(title)
    }

    /// A click shows the changes; conflicted files open in the editor, where the markers can be resolved.
    private func open() {
        if change.isConflicted { openFile() } else { workspace.openDiff(change, staged: staged) }
    }

    private func openFile() {
        guard kind != .deleted, let url, FileManager.default.fileExists(atPath: url.path) else { return }
        workspace.open(url)
    }

    private var spokenKind: String {
        switch kind {
        case .modified: "modified"
        case .added: "added"
        case .deleted: "deleted"
        case .renamed: "renamed"
        case .copied: "copied"
        case .typeChanged: "type changed"
        case .untracked: "untracked"
        case .conflicted: "merge conflict"
        case nil: "changed"
        }
    }

    private var color: Color {
        switch kind {
        case .modified, .typeChanged: .orange
        case .added, .untracked: .green
        case .deleted, .conflicted: .red
        case .renamed, .copied: .blue
        case nil: .secondary
        }
    }
}

private struct CommitRow: View {
    let commit: GitCommit
    let git: GitModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(commit.subject).lineLimit(1)
            HStack(spacing: 4) {
                ForEach(commit.refs.prefix(3), id: \.self) { ref in
                    Text(ref.replacingOccurrences(of: "HEAD -> ", with: ""))
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.18), in: .capsule)
                        .lineLimit(1)
                }
                Text("\(commit.author) · \(commit.date.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .help("\(commit.shortHash) — \(commit.subject)")
        .contextMenu {
            Button("Copy Commit Hash") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(commit.hash, forType: .string)
            }
            if git.repo != nil {
                Button("Open on GitHub") { git.openOnGitHub("/commit/\(commit.hash)") }
            }
        }
    }
}
