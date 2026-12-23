import Foundation

/// One saved state of a file in local history.
public struct LocalHistoryVersion: Sendable, Equatable, Identifiable {
    public let url: URL
    public let date: Date
    public var id: URL { url }
}

/// Every saved state of every file, kept outside the project (works without git, like VS Code's Timeline).
/// Identical consecutive states are stored once, each file keeps its newest `limit` versions, and big files are skipped.
public struct LocalHistory: Sendable {
    public let directory: URL
    public var limit = 50
    public static let maxFileSize = 2 * 1024 * 1024

    public init(directory: URL) { self.directory = directory }

    public static var standard: LocalHistory {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return LocalHistory(directory: support.appendingPathComponent("Ulna/History", isDirectory: true))
    }

    /// Records `text` as the newest state of `file`. Returns false when nothing was written (unchanged or too big).
    @discardableResult
    public func record(_ text: String, for file: URL, date: Date = Date()) -> Bool {
        let data = Data(text.utf8)
        guard data.count <= Self.maxFileSize else { return false }
        let folder = self.folder(for: file)
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let pathFile = folder.appendingPathComponent("path.txt")
            if !fileManager.fileExists(atPath: pathFile.path) { try Data(file.path.utf8).write(to: pathFile, options: .atomic) }
            let existing = versions(for: file)
            if let latest = existing.first, (try? Data(contentsOf: latest.url)) == data { return false }
            // Milliseconds keep two saves in the same second apart; never reuse an older stamp.
            var stamp = Int64((date.timeIntervalSince1970 * 1000).rounded())
            if let latest = existing.first { stamp = max(stamp, Int64((latest.date.timeIntervalSince1970 * 1000).rounded()) + 1) }
            try data.write(to: folder.appendingPathComponent("\(stamp).txt"), options: .atomic)
            for old in versions(for: file).dropFirst(limit) { try? fileManager.removeItem(at: old.url) }
            return true
        } catch {
            return false
        }
    }

    /// Newest first.
    public func versions(for file: URL) -> [LocalHistoryVersion] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(for: file).path)) ?? []
        return names.compactMap { name -> LocalHistoryVersion? in
            guard name.hasSuffix(".txt"), let millis = Int64(name.dropLast(4)) else { return nil }
            return LocalHistoryVersion(url: folder(for: file).appendingPathComponent(name),
                                       date: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
        }
        .sorted { $0.date > $1.date }
    }

    public func text(of version: LocalHistoryVersion) -> String? {
        (try? Data(contentsOf: version.url)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// A stable folder name per file path (FNV-1a), so renames start a fresh history.
    func folder(for file: URL) -> URL {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in file.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return directory.appendingPathComponent(String(hash, radix: 16), isDirectory: true)
    }
}
