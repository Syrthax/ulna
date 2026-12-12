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
        }
    }
}
