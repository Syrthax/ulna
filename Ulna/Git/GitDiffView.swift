import SwiftUI
import UlnaCore

/// One file's changes, shown in place of the editor. Stage, unstage or discard each hunk on its own.
struct GitDiffView: View {
    let workspace: WorkspaceModel
    let request: GitDiffRequest
    @State private var diff: FileDiff?
    @State private var failure: String?
    @State private var loading = true
    @State private var pendingDiscard: DiffHunk?

    private struct LoadKey: Equatable {
        let request: GitDiffRequest
        let revision: Int
    }

    private var git: GitModel { workspace.git }
    private var change: GitChange? { git.status.changes.first { $0.path == request.path } }
    private var url: URL? { git.repoRoot?.appendingPathComponent(request.path) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            content
        }
        .background(.background)
        .task(id: LoadKey(request: request, revision: git.revision)) { await load() }
        .confirmationDialog("Discard this change?", isPresented: Binding(
            get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } }
        ), titleVisibility: .visible, presenting: pendingDiscard) { hunk in
            Button("Discard Change", role: .destructive) {
                if let diff { git.apply(hunk, of: diff, action: .discard) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The lines go back to what is in the index. This can’t be undone.")
        }
        .accessibilityIdentifier("git.diff")
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "plusminus.circle").foregroundStyle(.secondary)
            Text((request.path as NSString).lastPathComponent).font(.headline)
            Text(request.staged ? "Staged" : "Working Tree")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.quaternary, in: .capsule)
            Text((request.path as NSString).deletingLastPathComponent)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer()
            if let diff, !diff.hunks.isEmpty {
                Text("+\(diff.hunks.reduce(0) { $0 + $1.addedCount })  −\(diff.hunks.reduce(0) { $0 + $1.removedCount })")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if let change, change.isUntracked || (!request.staged && diff?.hunks.isEmpty == false) {
                Button("Stage File", systemImage: "plus") { git.stage([change]) }
                    .help("Stage the whole file")
            }
            if change?.index != .deleted && change?.worktree != .deleted, let url, FileManager.default.fileExists(atPath: url.path) {
                Button("Open File", systemImage: "doc.text") { workspace.open(url) }
            }
            Button("Close", systemImage: "xmark") { workspace.closeDiff() }
                .labelStyle(.iconOnly)
                .keyboardShortcut(.cancelAction)
                .help("Close the diff (Esc)")
        }
        .buttonStyle(.ulnaIcon(inset: 4))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        if let failure {
            ContentUnavailableView("Can’t Show Changes", systemImage: "exclamationmark.triangle", description: Text(failure))
        } else if let diff {
            if diff.isBinary {
                ContentUnavailableView("Binary File", systemImage: "doc.zipper", description: Text("There is no text diff to show."))
            } else if diff.hunks.isEmpty {
                ContentUnavailableView("No Changes", systemImage: "checkmark.circle", description: Text("This file matches its \(request.staged ? "committed" : "staged") version."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(diff.hunks) { hunk in hunkView(hunk, diff) }
                    }
                    .padding(14)
                }
            }
        } else if loading {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func hunkView(_ hunk: DiffHunk, _ diff: FileDiff) -> some View {
        let untracked = change?.isUntracked == true && !request.staged
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(hunk.header)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if !untracked {
                    if request.staged {
                        Button("Unstage Hunk", systemImage: "minus") { git.apply(hunk, of: diff, action: .unstage) }
                    } else {
                        Button("Discard Hunk", systemImage: "arrow.uturn.backward") { pendingDiscard = hunk }
                        Button("Stage Hunk", systemImage: "plus") { git.apply(hunk, of: diff, action: .stage) }
                    }
                }
            }
            .buttonStyle(.ulnaIcon(inset: 3))
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.6))
            ForEach(hunk.lines) { line in lineView(line) }
        }
        .clipShape(.rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
    }

    private func lineView(_ line: DiffLine) -> some View {
        HStack(alignment: .top, spacing: 0) {
            number(line.oldNumber)
            number(line.newNumber)
            Text(sign(line.kind))
                .frame(width: 18)
                .foregroundStyle(line.kind == .added ? Color.green : line.kind == .removed ? Color.red : Color.secondary)
            Text(line.text.isEmpty ? " " : line.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 1)
        .background(background(line.kind))
        .foregroundStyle(line.kind == .noNewline ? Color.secondary : Color.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken(line))
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .frame(width: 44, alignment: .trailing)
            .foregroundStyle(.tertiary)
            .padding(.trailing, 6)
    }

    private func spoken(_ line: DiffLine) -> String {
        switch line.kind {
        case .added: "Added line \(line.newNumber ?? 0): \(line.text)"
        case .removed: "Removed line \(line.oldNumber ?? 0): \(line.text)"
        case .context: "Line \(line.newNumber ?? 0): \(line.text)"
        case .noNewline: "No newline at end of file"
        }
    }

    private func sign(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .context, .noNewline: ""
        }
    }

    private func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.16)
        case .removed: .red.opacity(0.16)
        case .context, .noNewline: .clear
        }
    }

    private func load() async {
        loading = diff == nil
        switch await git.diff(path: request.path, staged: request.staged) {
        case .success(let value):
            diff = value
            failure = nil
        case .failure(let error):
            failure = error.message
        }
        loading = false
    }
}
