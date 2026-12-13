import Observation
import Sparkle

/// Software updates through Sparkle. The feed is the appcast attached to the newest GitHub release; every update is
/// checked against the EdDSA public key in Info.plist before it is installed.
@MainActor
@Observable
final class UpdaterModel {
    static let shared = UpdaterModel()

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    private(set) var canCheck = false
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
        controller = SPUStandardUpdaterController(startingUpdater: start, updaterDelegate: nil, userDriverDelegate: nil)
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        automaticDownloads = controller.updater.automaticallyDownloadsUpdates
        canCheck = start
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }
}
