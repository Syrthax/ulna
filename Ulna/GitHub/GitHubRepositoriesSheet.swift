import AppKit
import Observation
import SwiftUI
import UlnaCore

@MainActor
@Observable
final class GitHubRepositoriesModel {
    enum Load { case loading, loaded, failed(String) }

    var repositories: [GitHubRepository] = []
    var local: [String: URL] = [:]
    var load = Load.loading
    var query = ""
    private(set) var cloning: String?
    var error: String?

    var filtered: [GitHubRepository] {
        let text = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return repositories }
        return repositories.filter { $0.fullName.lowercased().contains(text) || ($0.description?.lowercased().contains(text) ?? false) }
    }

    func reload(known: [URL]) async {
        load = .loading
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = LocalRepositories.commonRoots.map { home.appendingPathComponent($0) }
        async let index = Task.detached { LocalRepositories.index(roots: roots, known: known) }.value
        switch await GitHubCLI.repositories() {
        case .success(let list):
            repositories = list
            load = .loaded
        case .failure(let failure):
            load = .failed(failure.message)
        }
        local = await index
    }

    /// Opens the existing clone, or clones (asking where) and opens that.
    func choose(_ repository: GitHubRepository, workspace: WorkspaceModel, dismiss: @escaping () -> Void) {
        if let folder = local[repository.id], FileManager.default.fileExists(atPath: folder.path) {
            workspace.openFolder(folder)
            dismiss()
            return
        }
        guard let parent = Self.askDestination(for: repository) else { return }
        cloning = repository.id
        error = nil
        Task {
            let result = await GitHubCLI.clone(repository, into: parent)
            cloning = nil
            switch result {
            case .success(let folder):
                UserDefaults.standard.set(parent.path, forKey: "github.cloneParent")
                workspace.openFolder(folder)
                dismiss()
            case .failure(let failure):
                error = failure.message
            }
        }
    }

    private static func askDestination(for repository: GitHubRepository) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Clone Here"
        panel.message = "Choose where to clone \(repository.fullName)."
        let saved = UserDefaults.standard.string(forKey: "github.cloneParent")
        panel.directoryURL = URL(fileURLWithPath: saved ?? FileManager.default.homeDirectoryForCurrentUser.path)
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct GitHubRepositoriesSheet: View {
    let workspace: WorkspaceModel
    let account: GitHubAccountModel
    @State private var model = GitHubRepositoriesModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Open from GitHub").font(.title3.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).ulnaHoverLift()
            }
            .padding(16)
            if account.user == nil {
                signedOut
            } else {
                TextField("Search your repositories", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                content
            }
        }
        .frame(width: 560, height: 560)
        .task(id: account.user?.login) {
            guard account.user != nil else { return }
            await model.reload(known: RecentFolders.all + [workspace.rootURL].compactMap { $0 })
        }
        .alert("Couldn’t Clone", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.error ?? "")
        }
    }

    private var signedOut: some View {
        ContentUnavailableView {
            Label("Not signed in", systemImage: "person.crop.circle")
        } description: {
            Text("Sign in to GitHub to see your repositories here.")
        } actions: {
            Button("Sign In…") { dismiss(); account.presentSignIn() }.buttonStyle(.borderedProminent).ulnaHoverLift()
        }
    }

    @ViewBuilder private var content: some View {
        switch model.load {
        case .loading:
            ProgressView("Loading your repositories…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn’t load repositories", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { Task { await model.reload(known: RecentFolders.all) } }.ulnaHoverLift()
            }
        case .loaded:
            List(model.filtered) { repository in
                row(repository)
            }
            .listStyle(.inset)
            .overlay { if model.filtered.isEmpty { Text("No matching repositories.").foregroundStyle(.secondary) } }
        }
    }

    private func row(_ repository: GitHubRepository) -> some View {
        let folder = model.local[repository.id]
        return Button {
            model.choose(repository, workspace: workspace) { dismiss() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: repository.isPrivate ? "lock.fill" : (repository.isFork ? "tuningfork" : "book.closed"))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(repository.fullName).fontWeight(.medium)
                    if let description = repository.description, !description.isEmpty {
                        Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let folder {
                        Text((folder.path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                if model.cloning == repository.id {
                    ProgressView().controlSize(.small)
                } else if folder != nil {
                    Label("On this Mac", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                } else {
                    Label("Clone", systemImage: "arrow.down.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.ulnaIcon(inset: 3, cornerRadius: 8))
        .disabled(model.cloning != nil)
    }
}
