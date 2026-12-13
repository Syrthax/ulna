import Foundation

/// Appends the extension host's output to `~/Library/Logs/Ulna/extension-host.log`, so a crash or an error loop can
/// be read afterwards (the in-memory log dies with the window). Writes happen off the main thread; the file rotates
/// to `extension-host.1.log` at 2 MB, so it never grows without bound.
final class HostLogFile: @unchecked Sendable {
    private let queue = DispatchQueue(label: "ulna.host-log", qos: .utility)
    private let url: URL
    private let maxBytes = 2_000_000
    private var handle: FileHandle?
    private var size = 0

    init() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Ulna")
        url = folder.appendingPathComponent("extension-host.log")
    }

    func append(_ text: String) {
        queue.async { [self] in
            if handle == nil { open() }
            guard let handle else { return }
            let data = Data(text.utf8)
            try? handle.write(contentsOf: data)
            size += data.count
            if size > maxBytes { rotate() }
        }
    }

    private func open() {
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: url.path) { manager.createFile(atPath: url.path, contents: nil) }
        guard let opened = try? FileHandle(forWritingTo: url) else { return }
        size = Int((try? opened.seekToEnd()) ?? 0)
        handle = opened
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        let older = url.deletingLastPathComponent().appendingPathComponent("extension-host.1.log")
        try? FileManager.default.removeItem(at: older)
        try? FileManager.default.moveItem(at: url, to: older)
        size = 0
    }
}
