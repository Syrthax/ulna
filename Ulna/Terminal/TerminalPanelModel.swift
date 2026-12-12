import AppKit
import Observation

/// The bottom panel's terminals for one window.
@MainActor
@Observable
final class TerminalPanelModel {
    private(set) var sessions: [TerminalSession] = []
    var activeID: TerminalSession.ID?
    var isVisible = false
    /// Bumped to move keyboard focus into the active terminal.
    private(set) var focusRequest = 0
    var height: CGFloat = UserDefaults.standard.double(forKey: "terminal.height") > 0
        ? UserDefaults.standard.double(forKey: "terminal.height") : 260 {
        didSet { UserDefaults.standard.set(height, forKey: "terminal.height") }
    }

    @ObservationIgnored private var counter = 0
    @ObservationIgnored private var preferencesObserver: NSObjectProtocol?

    init() {
        preferencesObserver = NotificationCenter.default.addObserver(
            forName: PreferencesObserver.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                for session in self?.sessions ?? [] {
                    session.view.optionAsMetaKey = Preferences.optionAsMeta
                    TerminalAppearance.apply(to: session.view)
                }
            }
        }
    }

    isolated deinit {
        if let preferencesObserver { NotificationCenter.default.removeObserver(preferencesObserver) }
    }

    var active: TerminalSession? { sessions.first { $0.id == activeID } ?? sessions.last }

    /// Opens a new shell in `directory` and shows it.
    func newTerminal(in directory: URL?, title: String? = nil) {
        counter += 1
        let session = TerminalSession(directory: directory, number: counter, title: title)
        session.onExit = { [weak self] session in self?.remove(session) }
        sessions.append(session)
        activeID = session.id
        isVisible = true
        focusRequest += 1
    }

    /// The dedicated "Run" terminal: reused for every run, created when missing, brought to the front.
    func runTerminal(in directory: URL?) -> TerminalSession {
        if let existing = sessions.first(where: { $0.isRunTerminal && !$0.hasExited }) {
            activeID = existing.id
            isVisible = true
            return existing
        }
        counter += 1
        let session = TerminalSession(directory: directory, number: counter, title: "Run")
        session.isRunTerminal = true
        session.onExit = { [weak self] session in self?.remove(session) }
        sessions.append(session)
        activeID = session.id
        isVisible = true
        return session
    }

    /// ⌃`: show (creating a shell if there's none) and focus, or hide.
    func toggle(in directory: URL?) {
        if isVisible {
            isVisible = false
        } else if sessions.isEmpty {
            newTerminal(in: directory)
        } else {
            isVisible = true
            focusRequest += 1
        }
    }

    func focus() {
        guard active != nil else { return }
        isVisible = true
        focusRequest += 1
    }

    func activate(_ session: TerminalSession) {
        activeID = session.id
        focusRequest += 1
    }

    func kill(_ session: TerminalSession? = nil) {
        guard let session = session ?? active else { return }
        session.terminate()
        remove(session)
    }

    func clear() { active?.clear() }

    /// Types `text` into the active terminal (opening one if needed) and runs it.
    func run(_ text: String, in directory: URL?) {
        if active == nil { newTerminal(in: directory) }
        isVisible = true
        let command = text.hasSuffix("\n") ? text : text + "\n"
        active?.send(command)
        focusRequest += 1
    }

    func shutdown() {
        for session in sessions { session.terminate() }
        sessions.removeAll()
        isVisible = false
    }

    private func remove(_ session: TerminalSession) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions.remove(at: index)
        if activeID == session.id {
            activeID = sessions.indices.contains(index) ? sessions[index].id : sessions.last?.id
        }
        // Like VS Code: closing the last terminal closes the panel.
        if sessions.isEmpty { isVisible = false }
    }
}
