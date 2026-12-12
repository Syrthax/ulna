import Foundation
import MetricKit
import UlnaCore

/// Collects crash, hang and resource-exception reports from the system (MetricKit) and keeps them on this Mac.
/// Nothing is uploaded: the person can attach a report to an issue themselves.
final class CrashReporter: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashReporter()

    /// The previous run ended without a normal quit (crash, force quit, power loss).
    private(set) var endedUncleanlyLastTime = false

    private static let keepCount = 25
    private let fileManager = FileManager.default

    var directory: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fileManager.temporaryDirectory
        return base.appendingPathComponent("Ulna/Diagnostics", isDirectory: true)
    }

    private var runMarker: URL { directory.appendingPathComponent(".running") }

    /// Call once at launch.
    func start() {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        endedUncleanlyLastTime = fileManager.fileExists(atPath: runMarker.path)
        if endedUncleanlyLastTime { Log.app.error("The previous run did not exit cleanly") }
        fileManager.createFile(atPath: runMarker.path, contents: Data())
        MXMetricManager.shared.add(self)
        // Reports that arrived while the app wasn't running.
        let past = MXMetricManager.shared.pastDiagnosticPayloads
        if !past.isEmpty { save(past) }
    }

    /// Call on a normal quit.
    func markCleanExit() {
        try? fileManager.removeItem(at: runMarker)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        save(payloads)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {}

    // MARK: - Reports on disk

    var reports: [URL] {
        let files = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func save(_ payloads: [MXDiagnosticPayload]) {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for payload in payloads {
            let stamp = ISO8601DateFormatter().string(from: payload.timeStampEnd).replacingOccurrences(of: ":", with: "-")
            let name = "diagnostic-\(stamp)-\(Self.summary(payload)).json"
            let url = directory.appendingPathComponent(name)
            guard !fileManager.fileExists(atPath: url.path) else { continue }
            try? payload.jsonRepresentation().write(to: url, options: .atomic)
            Log.app.error("Saved diagnostic report \(name, privacy: .public)")
        }
        for stale in reports.dropFirst(Self.keepCount) { try? fileManager.removeItem(at: stale) }
    }

    private static func summary(_ payload: MXDiagnosticPayload) -> String {
        var parts: [String] = []
        if let count = payload.crashDiagnostics?.count, count > 0 { parts.append("crash\(count)") }
        if let count = payload.hangDiagnostics?.count, count > 0 { parts.append("hang\(count)") }
        if let count = payload.cpuExceptionDiagnostics?.count, count > 0 { parts.append("cpu\(count)") }
        if let count = payload.diskWriteExceptionDiagnostics?.count, count > 0 { parts.append("disk\(count)") }
        return parts.isEmpty ? "report" : parts.joined(separator: "-")
    }
}
