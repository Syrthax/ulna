import AppKit
import Observation
import UlnaCore

/// The GitHub login Ulna borrows from the `gh` CLI. One instance serves every window.
@MainActor
@Observable
final class GitHubAccountModel {
    static let shared = GitHubAccountModel()

    enum SignInPhase: Equatable {
        case idle
        case starting
        case waiting(code: String)
        case failed(String)
    }

    /// nil until the first check finishes.
    private(set) var state: GitHubAccountState?
    var showSignIn = false
    /// Full profile and the last year of contributions, for Settings → GitHub. Loaded on demand.
    private(set) var profile = Loadable<GitHubProfile>.idle
    private(set) var contributions = Loadable<ContributionCalendar>.idle
    private(set) var phase = SignInPhase.idle
    @ObservationIgnored private var login: GitHubCLI.Login?
    @ObservationIgnored private var started = false
    @ObservationIgnored private static let promptedKey = "github.signInPrompted"

    var user: GitHubUser? {
        if case .signedIn(let user) = state { return user }
        return nil
    }

    /// Runs once per launch (from whichever window appears first): reads the login, and offers sign-in a single time
    /// ever. Declining, or signing out later, is respected: after that the profile row is the only way in.
    func bootstrap() async {
        guard !started else { return }
        started = true
        await refresh()
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.promptedKey), user == nil, state != nil else { return }
        defaults.set(true, forKey: Self.promptedKey)
        showSignIn = true
    }

    func refresh() async {
        state = await GitHubCLI.state()
    }

    /// Fetches the profile and contribution graph for the signed-in user. Cached until `force`.
    func loadDetails(force: Bool = false) async {
        if state == nil { await refresh() }
        guard user != nil else {
            profile = .idle
            contributions = .idle
            return
        }
        if !force, case .loaded = profile, case .loaded = contributions { return }
        profile = .loading
        contributions = .loading
        async let fetchedProfile = GitHubCLI.profile()
        async let fetchedCalendar = GitHubCLI.contributions()
        let (loadedProfile, loadedCalendar) = await (fetchedProfile, fetchedCalendar)
        profile = loadedProfile.map { .loaded($0) } ?? .failed
        contributions = loadedCalendar.map { .loaded($0) } ?? .failed
    }

    func presentSignIn() {
        phase = .idle
        showSignIn = true
    }

    func startSignIn() {
        cancelSignIn()
        phase = .starting
        let session = GitHubCLI.Login()
        login = session
        Task {
            await session.start()
            for await event in session.events {
                switch event {
                case .code(let code, let url):
                    phase = .waiting(code: code)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    NSWorkspace.shared.open(url)
                case .finished(let success, let message):
                    if success {
                        await refresh()
                        phase = .idle
                        showSignIn = false
                    } else if phase != .idle {
                        phase = .failed(message)
                    }
                }
            }
        }
    }

    func cancelSignIn() {
        login?.cancel()
        login = nil
        phase = .idle
    }

    func dismissSignIn() {
        cancelSignIn()
        showSignIn = false
    }

    func signOut() {
        Task {
            await GitHubCLI.signOut()
            await refresh()
            profile = .idle
            contributions = .idle
        }
    }
}
