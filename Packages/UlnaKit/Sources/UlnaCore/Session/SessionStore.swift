import CryptoKit
import Foundation

/// One open tab as it was when the session was saved.
public struct SessionTab: Codable, Sendable, Equatable {
    public var path: String
    /// UTF-16 offset of the caret.
    public var cursor: Int
    public var scrollY: Double
    /// File name (inside the session's buffer folder) holding unsaved text, when the tab had unsaved changes.
    public var unsavedFile: String?
    /// The file's modification time when the buffer was taken, to notice edits made behind our back.
    public var diskModified: Double?
    public var preview: Bool

    public init(path: String, cursor: Int = 0, scrollY: Double = 0, unsavedFile: String? = nil,
                diskModified: Double? = nil, preview: Bool = false) {
        self.path = path
        self.cursor = cursor
        self.scrollY = scrollY
        self.unsavedFile = unsavedFile
        self.diskModified = diskModified
        self.preview = preview
    }
}

public struct SessionSnapshot: Codable, Sendable, Equatable {
    public var version = 1
    public var folder: String
    public var tabs: [SessionTab]
    public var activePath: String?
    public var sidebarMode: String?
    /// Zero-based breakpoint lines by file path. Optional: sessions saved before breakpoints existed lack it.
    public var breakpoints: [String: [Int]]?

    public init(folder: String, tabs: [SessionTab], activePath: String?, sidebarMode: String?, breakpoints: [String: [Int]]? = nil) {
        self.folder = folder
        self.tabs = tabs
        self.activePath = activePath
        self.sidebarMode = sidebarMode
        self.breakpoints = breakpoints
    }
}

/// Saves and loads a folder's session (open tabs, caret and scroll, unsaved text) under one directory.
/// Every write is atomic, so a crash while saving leaves the previous session intact.
public struct SessionStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var standard: SessionStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return SessionStore(directory: base.appendingPathComponent("Ulna/Sessions", isDirectory: true))
    }

    private func folderDirectory(for folder: URL) -> URL {
        let digest = SHA256.hash(data: Data(folder.standardizedFileURL.path.utf8))
        let name = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name, isDirectory: true)
    }

    private func buffersDirectory(for folder: URL) -> URL {
        folderDirectory(for: folder).appendingPathComponent("buffers", isDirectory: true)
    }

    /// Writes the snapshot and the given unsaved texts (keyed by tab path); buffers no longer needed are removed.
    public func save(_ snapshot: SessionSnapshot, folder: URL, buffers: [String: String]) {
        var snapshot = snapshot
        let fileManager = FileManager.default
        let bufferDirectory = buffersDirectory(for: folder)
        do {
            try fileManager.createDirectory(at: bufferDirectory, withIntermediateDirectories: true)
            var keep = Set<String>()
            for index in snapshot.tabs.indices {
                let tab = snapshot.tabs[index]
                guard let text = buffers[tab.path] else {
                    snapshot.tabs[index].unsavedFile = nil
                    continue
                }
                let digest = SHA256.hash(data: Data(tab.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
                let name = digest + ".txt"
                try Data(text.utf8).write(to: bufferDirectory.appendingPathComponent(name), options: .atomic)
                snapshot.tabs[index].unsavedFile = name
                keep.insert(name)
            }
            for stale in (try? fileManager.contentsOfDirectory(atPath: bufferDirectory.path)) ?? [] where !keep.contains(stale) {
                try? fileManager.removeItem(at: bufferDirectory.appendingPathComponent(stale))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(snapshot).write(
                to: folderDirectory(for: folder).appendingPathComponent("session.json"), options: .atomic
            )
        } catch {
            Log.files.error("Couldn’t save the session: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func load(folder: URL) -> SessionSnapshot? {
        let url = folderDirectory(for: folder).appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(SessionSnapshot.self, from: data),
              snapshot.version == 1 else { return nil }
        return snapshot
    }

    public func unsavedText(_ tab: SessionTab, folder: URL) -> String? {
        guard let name = tab.unsavedFile, !name.contains("/") else { return nil }
        return try? String(contentsOf: buffersDirectory(for: folder).appendingPathComponent(name), encoding: .utf8)
    }

    public func clear(folder: URL) {
        try? FileManager.default.removeItem(at: folderDirectory(for: folder))
    }
}
