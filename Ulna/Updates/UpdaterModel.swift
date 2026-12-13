import Foundation
import Observation
import Sparkle

/// What the updater is doing right now, as shown on the Updates settings page.
enum UpdateStatus: Equatable {
    case idle
    case checking
    case upToDate
    case available(version: String)
    case downloading(version: String?)
    case installing(version: String?)
    case readyToInstall(version: String?)
    case failed(message: String)
}

/// Events forwarded from Sparkle's delegate callbacks (which may arrive on any thread) to the main actor.
enum UpdateEvent: Sendable {
    case foundUpdate(version: String, notes: String?)
    case noUpdate
    case willDownload(version: String)
    case extracting
    case willInstall
    /// Downloaded and verified; `install` quits Ulna, installs and relaunches right now.
    case readyToRelaunch(version: String, install: InstallAction)
    case userChoice(install: Bool, version: String)
    case failed(message: String)
    case cycleFinished(failed: Bool)
}

/// Sparkle's "install now and relaunch" block, which Sparkle hands over without a Sendable promise. It is only ever
/// called on the main actor.
struct InstallAction: @unchecked Sendable {
    let run: () -> Void
}

/// Software updates through Sparkle. The feed is the appcast attached to the newest GitHub release; every update is
/// checked against the EdDSA public key in Info.plist before it is installed. Sparkle's own window still performs the
/// install; this model only mirrors what it reports so Settings can show live status.
@MainActor
@Observable
final class UpdaterModel {
    static let shared = UpdaterModel()

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private let delegate: UpdaterDelegate
    private(set) var canCheck = false
    private(set) var status = UpdateStatus.idle
    private(set) var lastCheckDate: Date?
    /// The release notes (HTML) from the appcast entry of the update on offer.
    private(set) var releaseNotes: String?
    /// Installs the downloaded update and relaunches; set once an update is downloaded and waiting.
    private(set) var installNow: InstallAction?

    /// An update is on offer, downloading or waiting to install: the toolbar bell shows.
    var hasPendingUpdate: Bool {
        switch status {
        case .available, .downloading, .installing, .readyToInstall: true
        default: false
        }
    }

    var pendingVersion: String? { version }
    var automaticChecks: Bool {
        didSet { controller.updater.automaticallyChecksForUpdates = automaticChecks }
    }

    /// Whether new versions are downloaded and installed without asking (on quit). Off: Sparkle asks first.
    var automaticDownloads: Bool {
        didSet { controller.updater.automaticallyDownloadsUpdates = automaticDownloads }
    }

    private init() {
        #if DEBUG
        // Development builds never ask to replace themselves with a release.
        let start = false
        #else
        let start = true
        #endif
        let delegate = UpdaterDelegate { event in
            Task { @MainActor in UpdaterModel.shared.handle(event) }
        }
        self.delegate = delegate
        controller = SPUStandardUpdaterController(startingUpdater: start, updaterDelegate: delegate, userDriverDelegate: nil)
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        automaticDownloads = controller.updater.automaticallyDownloadsUpdates
        lastCheckDate = controller.updater.lastUpdateCheckDate
        canCheck = start
        // Look for a new version on every launch, not just once a day.
        if start { controller.updater.checkForUpdatesInBackground() }
    }

    /// True while a check or an update is in flight (the button is disabled meanwhile).
    var isBusy: Bool {
        switch status {
        case .checking, .downloading, .installing: true
        default: false
        }
    }

    func checkForUpdates() {
        guard canCheck else { return }
        if case .checking = status { return }
        status = .checking
        controller.checkForUpdates(nil)
    }

    func handle(_ event: UpdateEvent) {
        lastCheckDate = controller.updater.lastUpdateCheckDate
        switch event {
        case .foundUpdate(let version, let notes):
            status = .available(version: version)
            releaseNotes = notes
            UpdateNotifier.announce(version: version)
        case .noUpdate:
            status = .upToDate
        case .willDownload(let version):
            status = .downloading(version: version)
        case .extracting:
            status = .installing(version: version)
        case .willInstall:
            status = .readyToInstall(version: version)
        case .readyToRelaunch(let version, let install):
            status = .readyToInstall(version: version)
            installNow = install
            InstallPrompt.show(version: version) { [weak self] in self?.relaunchNow() }
        case .userChoice(let install, let version):
            // Installing starts the download; "Later"/"Skip" leaves the update on offer.
            status = install ? .downloading(version: version) : .available(version: version)
        case .failed(let message):
            status = .failed(message: message)
        case .cycleFinished(let failed):
            // A check that ended without a verdict (e.g. the user closed Sparkle's window) goes back to resting.
            if case .checking = status, !failed { status = .upToDate }
        }
    }

    func relaunchNow() {
        guard let action = installNow else { return }
        installNow = nil
        action.run()
    }

    private var version: String? {
        switch status {
        case .available(let ver): ver
        case .downloading(let ver), .installing(let ver), .readyToInstall(let ver): ver
        default: nil
        }
    }
}

/// Sparkle's callbacks, flattened into `UpdateEvent`s. Methods are `nonisolated`, so nothing here touches
/// main-actor state; the handler hops to the main actor itself.
private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate, @unchecked Sendable {
    private let handler: @Sendable (UpdateEvent) -> Void
    init(handler: @escaping @Sendable (UpdateEvent) -> Void) { self.handler = handler }

    private static func isNoUpdate(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == SUSparkleErrorDomain && ns.code == Int(SUError.noUpdateError.rawValue)
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        handler(.foundUpdate(version: item.displayVersionString, notes: item.itemDescription))
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        handler(.noUpdate)
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        handler(.willDownload(version: item.displayVersionString))
    }

    func updater(_ updater: SPUUpdater, willExtractUpdate item: SUAppcastItem) {
        handler(.extracting)
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        handler(.willInstall)
    }

    /// The update is downloaded and would install when Ulna quits. Taking over the "install now" block lets
    /// Ulna ask first (with a countdown) instead of leaving a downloaded update unapplied.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        handler(.readyToRelaunch(version: item.displayVersionString, install: InstallAction(run: immediateInstallHandler)))
        return true
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        handler(.userChoice(install: choice == .install, version: item.displayVersionString))
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        guard !Self.isNoUpdate(error) else { return }
        handler(.failed(message: error.localizedDescription))
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        handler(.cycleFinished(failed: error.map { !Self.isNoUpdate($0) } ?? false))
    }
}
