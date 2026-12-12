import Foundation
import Observation
import UlnaCore

/// Marketplace search results and installed extensions. Shared by every window (one store on disk).
struct DownloadState: Equatable {
    /// 0...1, `nil` while the size is unknown.
    var progress: Double?
    var isPaused = false
    /// The file is here and being unpacked.
    var isInstalling = false
}

@MainActor
@Observable
final class ExtensionsModel {
    static let shared = ExtensionsModel()

    var query = ""
    private(set) var results: [MarketplaceExtension] = []
    private(set) var total = 0
    private(set) var isSearching = false
    private(set) var searchError: String?
    private(set) var installed: [InstalledExtension] = []
    private(set) var downloads: [String: DownloadState] = [:]
    var errorMessage: String?

    @ObservationIgnored private let store = ExtensionStore()
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var tasks: [String: DownloadTask] = [:]

    init() { installed = store.installed() }

    func installedVersion(of item: MarketplaceExtension) -> String? { installed.first { $0.id == item.id }?.version }

    /// Runs a search; call from `.task(id: query)` so typing cancels and restarts it.
    func search() async {
        searchGeneration += 1
        let token = searchGeneration
        let text = query
        if !text.isEmpty {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, token == searchGeneration else { return }
        }
        isSearching = true
        let outcome = await OpenVSXClient.search(query: text)
        guard token == searchGeneration, !Task.isCancelled else { return }
        isSearching = false
        switch outcome {
        case .success(let found):
            results = found.extensions
            total = found.total
            searchError = nil
        case .failure(let failure):
            if !failure.message.isEmpty { searchError = failure.message }
        }
    }

    func install(_ item: MarketplaceExtension) {
        guard downloads[item.id] == nil else { return }
        let id = item.id
        downloads[id] = DownloadState(progress: 0)
        Task {
            // Search results don't list per-platform builds; the full record does.
            var full = item
            if item.downloads == nil, let looked = await OpenVSXClient.lookup(namespace: item.namespace, name: item.name) { full = looked }
            guard let text = full.downloadURL, let url = URL(string: text), url.scheme == "https" else {
                downloads[id] = nil
                errorMessage = "This extension has no download."
                return
            }
            guard downloads[id] != nil else { return }
            let task = DownloadTask(url: url) { [weak self] event in
                Task { @MainActor in self?.handle(event, for: id) }
            }
            tasks[id] = task
            task.start()
        }
    }

    /// The ring's square: pauses a running download, resumes a paused one.
    func togglePause(_ id: String) {
        guard let task = tasks[id], var state = downloads[id], !state.isInstalling else { return }
        if state.isPaused { task.resume() } else { task.pause() }
        state.isPaused.toggle()
        downloads[id] = state
    }

    func cancelDownload(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        downloads[id] = nil
    }

    private func handle(_ event: DownloadTask.Event, for id: String) {
        guard downloads[id] != nil else { return }
        switch event {
        case .progress(let value):
            if downloads[id]?.isPaused == false { downloads[id]?.progress = value }
        case .failed(let message):
            tasks[id] = nil
            downloads[id] = nil
            errorMessage = message
        case .finished(let file):
            tasks[id] = nil
            downloads[id]?.isInstalling = true
            downloads[id]?.progress = 1
            Task {
                let outcome = await store.install(vsix: file)
                try? FileManager.default.removeItem(at: file)
                downloads[id] = nil
                if case .failure(let failure) = outcome { errorMessage = failure.message }
                installed = store.installed()
                NotificationCenter.default.post(name: .ulnaExtensionsChanged, object: nil)
            }
        }
    }

    func uninstall(_ item: InstalledExtension) {
        if case .failure(let failure) = store.uninstall(item) { errorMessage = failure.message }
        installed = store.installed()
        NotificationCenter.default.post(name: .ulnaExtensionsChanged, object: nil)
    }
}
