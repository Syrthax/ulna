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

    private init() {
        #if DEBUG
        // Development builds never ask to replace themselves with a release.
        let start = false
        #else
        let start = true
        #endif
        controller = SPUStandardUpdaterController(startingUpdater: start, updaterDelegate: nil, userDriverDelegate: nil)
        automaticChecks = controller.updater.automaticallyChecksForUpdates
        canCheck = start
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }
}
