import AppKit
import Observation
import Foundation
import UlnaCore

/// Reopening where you left off: tabs, caret, scroll, preview mode and unsaved text, per folder.
extension WorkspaceModel {
    func scheduleSessionSave() {
        guard !isRestoringSession, rootURL != nil else { return }
        sessionTask?.cancel()
        sessionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveSessionNow()
        }
    }

    func saveSessionNow() {
        guard !isRestoringSession, let root = rootURL else { return }
        sessionTask?.cancel()
        var tabs: [SessionTab] = []
        var buffers: [String: String] = [:]
        for document in documents {
            let view = document.viewState
            tabs.append(SessionTab(
                path: document.url.path, cursor: view.cursor, scrollY: view.scrollY,
                diskModified: document.savedDiskTime, preview: document.viewMode == .preview
            ))
            if document.isDirty, !discardUnsavedInSession { buffers[document.url.path] = document.text }
        }
        let snapshot = SessionSnapshot(
            folder: root.path, tabs: tabs, activePath: activeDocument?.url.path,
            sidebarMode: sidebarMode == .container ? nil : sidebarMode.rawValue,
            breakpoints: debug.breakpoints.isEmpty ? nil
                : Dictionary(uniqueKeysWithValues: debug.breakpoints.map { ($0.key.path, $0.value.sorted()) })
        )
        SessionStore.standard.save(snapshot, folder: root, buffers: buffers)
    }

    /// Reopens the folder's saved tabs. Does nothing when something is already open.
    func restoreSession() {
        let store = SessionStore.standard
        guard documents.isEmpty, let root = rootURL, let snapshot = store.load(folder: root) else { return }
        isRestoringSession = true
        defer { isRestoringSession = false }
        if let mode = snapshot.sidebarMode.flatMap(SidebarMode.init(rawValue:)) { sidebarMode = mode }
        if let saved = snapshot.breakpoints {
            debug.setBreakpoints(Dictionary(uniqueKeysWithValues: saved.map { (URL(fileURLWithPath: $0.key).standardizedFileURL, Set($0.value)) }))
        }
        for tab in snapshot.tabs where FileManager.default.fileExists(atPath: tab.path) {
            let url = URL(fileURLWithPath: tab.path).standardizedFileURL
            open(url, remember: false)
            guard let document = documents.first(where: { $0.url == url }) else { continue }
            if let text = store.unsavedText(tab, folder: root) {
                document.adoptUnsavedText(text, diskModified: tab.diskModified)
            }
            document.restoreView(cursor: tab.cursor, scrollY: tab.scrollY)
            if tab.preview, document.isPreviewable { document.viewMode = .preview }
        }
        if let path = snapshot.activePath, let active = documents.first(where: { $0.url.path == path }) {
            activeDocumentID = active.id
        }
        treeSelection = activeDocument?.url
    }
}

/// Files and folders opened recently, for File → Open Recent. Also tells macOS (Dock menu, Open Recent in panels).
@MainActor
@Observable
final class RecentItems {
    static let shared = RecentItems()
    private static let key = "recentFiles"
    private static let limit = 10

    private(set) var files: [URL] = RecentItems.load()
    private(set) var folders: [URL] = RecentFolders.all

    private static func load() -> [URL] {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(file url: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        paths.removeAll { $0 == url.path }
        paths.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(Self.limit)), forKey: Self.key)
        files = Self.load()
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        SpotlightIndex.add(file: url)
    }

    /// `RecentFolders.add` has already recorded it.
    func add(folder url: URL) {
        folders = RecentFolders.all
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        SpotlightIndex.add(folder: url)
    }

    func clear() {
        UserDefaults.standard.removeObject(forKey: Self.key)
        UserDefaults.standard.removeObject(forKey: "recentFolders")
        files = []
        folders = []
        NSDocumentController.shared.clearRecentDocuments(nil)
        SpotlightIndex.clear()
    }
}
