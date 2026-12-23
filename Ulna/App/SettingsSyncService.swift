import AppKit
import Observation
import UlnaCore

/// Keeps settings, keyboard shortcuts, themes and the extension list in step between Macs through a file in
/// iCloud Drive (`Ulna/Settings.json`). Off until turned on in Settings. Newest write wins.
@MainActor
@Observable
final class SettingsSyncService {
    static let shared = SettingsSyncService()
    static let enabledKey = "sync.iCloudDrive"
    private static let deviceKey = "sync.deviceID"
    private static let appliedKey = "sync.lastApplied"

    enum Status: Equatable { case off, noICloudDrive, synced(Date), applied(from: String, Date), failed(String) }

    private(set) var status = Status.off
    /// Extensions the other Mac has and this one doesn't.
    private(set) var missingExtensions: [String] = []

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var applying = false
    @ObservationIgnored private var lastWritten: [String: SettingValue]?

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// The keys that travel: every setting with a default, themes and shortcuts. Never sync state, window sizes or
    /// the sync switch itself.
    private var syncedKeys: Set<String> {
        Set(Preferences.defaults.keys).union([Preferences.Key.colorTheme, Preferences.Key.iconTheme, ShortcutStore.defaultsKey])
    }

    private var file: URL? {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "UlnaSyncFile") { return URL(fileURLWithPath: path) }
        #endif
        let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        guard FileManager.default.fileExists(atPath: drive.path) else { return nil }
        return drive.appendingPathComponent("Ulna/Settings.json")
    }

    private var device: String {
        if let id = UserDefaults.standard.string(forKey: Self.deviceKey) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Self.deviceKey)
        return id
    }

    func start() {
        guard observers.isEmpty else { return }
        let changed: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { SettingsSyncService.shared.localChanged() } }
        let active: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { SettingsSyncService.shared.pull() } }
        observers = [
            NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main, using: changed),
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: active),
        ]
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { SettingsSyncService.shared.pull() }
        }
        refresh()
    }

    /// The switch changed, or the app started: pull first (another Mac may be newer), then push.
    func refresh() {
        guard Self.isEnabled else { status = .off; missingExtensions = []; return }
        guard file != nil else { status = .noICloudDrive; return }
        pull()
        push()
    }

    // MARK: - Local → file

    private func localValues() -> [String: SettingValue] {
        var values: [String: SettingValue] = [:]
        let defaults = UserDefaults.standard
        for key in syncedKeys {
            if let raw = defaults.object(forKey: key), let value = SettingValue(raw) { values[key] = value }
        }
        return values
    }

    private func localChanged() {
        guard Self.isEnabled, !applying else { return }
        // UserDefaults reports every write (window sizes, recents…): only synced values matter.
        guard localValues() != lastWritten else { return }
        writeTask?.cancel()
        writeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.push()
        }
    }

    private func push() {
        guard Self.isEnabled, let file else { return }
        let values = localValues()
        if let remote = read(file), remote.values == values,
           Set(remote.extensions.map { $0.lowercased() }) == Set(installedExtensions().map { $0.lowercased() }) {
            lastWritten = values
            if case .applied = status {} else { status = .synced(remote.updated) }
            return
        }
        let now = Date()
        let snapshot = SettingsSnapshot(device: device, deviceName: Host.current().localizedName ?? "Mac", updated: now,
                                        values: values, extensions: installedExtensions())
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = SettingsSync.encode(snapshot) else { return }
            try data.write(to: file, options: .atomic)
            lastWritten = values
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.appliedKey)
            status = .synced(now)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    // MARK: - File → local

    func pull() {
        guard Self.isEnabled, let file, let remote = read(file) else { return }
        missingExtensions = SettingsSync.missingExtensions(remote: remote, installed: installedExtensions())
        let lastApplied = UserDefaults.standard.double(forKey: Self.appliedKey)
        guard remote.device != device, remote.updated.timeIntervalSince1970 > lastApplied else { return }
        let changes = SettingsSync.changes(from: remote, local: localValues(), allowed: syncedKeys)
        applying = true
        for (key, value) in changes { UserDefaults.standard.set(value.plist, forKey: key) }
        applying = false
        lastWritten = localValues()
        UserDefaults.standard.set(remote.updated.timeIntervalSince1970, forKey: Self.appliedKey)
        if !changes.isEmpty { status = .applied(from: remote.deviceName, remote.updated) } else { status = .synced(remote.updated) }
    }

    private func read(_ file: URL) -> SettingsSnapshot? {
        // iCloud may hold only a placeholder until asked to download it.
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        guard let data = try? Data(contentsOf: file) else { return nil }
        return SettingsSync.decode(data)
    }

    private func installedExtensions() -> [String] {
        ExtensionStore().installed().map { "\($0.publisher).\($0.name)" }
    }

    // MARK: - Extensions

    func installMissing() {
        let wanted = missingExtensions
        Task {
            for id in wanted {
                let parts = id.split(separator: ".", maxSplits: 1).map(String.init)
                guard parts.count == 2, let item = await OpenVSXClient.lookup(namespace: parts[0], name: parts[1]) else { continue }
                ExtensionsModel.shared.install(item)
            }
        }
        missingExtensions = []
    }
}
