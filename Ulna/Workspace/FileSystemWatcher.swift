import CoreServices
import Foundation
import UlnaCore

/// Watches a folder tree with FSEvents and calls `onChange` (on the main actor, coalesced) when anything
/// outside `.git` changes. Stops when released.
@MainActor
final class FileSystemWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void
    private var pending: Task<Void, Never>?
    nonisolated let rootPath: String

    init?(root: URL, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        self.rootPath = root.path
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileSystemWatcher>.fromOpaque(info).takeUnretainedValue()
            let root = watcher.rootPath
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            let relevant = list.prefix(count).contains { !FileScanner.isIgnoredForWatching($0, root: root) }
            guard relevant else { return }
            MainActor.assumeIsolated { watcher.schedule() }
        }
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [root.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15, FSEventStreamCreateFlags(flags)
        ) else {
            Log.files.error("FSEvents unavailable for \(root.path, privacy: .public)")
            return nil
        }
        self.stream = stream
        // Delivered on the main queue, so the callback really is on the main actor.
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
    }

    isolated deinit {
        pending?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.onChange()
        }
    }
}
