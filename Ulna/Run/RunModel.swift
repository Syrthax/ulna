import AppKit
import Observation
import UlnaCore

/// The Run button: picks how to compile/interpret the active file, checks the toolchain is there, runs it in the
/// dedicated "Run" terminal, and — when it fails because the compiler/interpreter is missing or too old — explains
/// how to install or update it.
@MainActor
@Observable
final class RunModel {
    enum Phase: Equatable { case idle, checking, running }

    private(set) var phase = Phase.idle
    /// Shown as a sheet when set.
    var problem: ToolchainProblem?
    /// Whether Homebrew is installed, for the sheet (fix commands mostly use it).
    private(set) var hasHomebrew = true
    /// A run failed for a reason other than the toolchain: the error's location if the output names one.
    @ObservationIgnored var onFailure: ((RunFailure) -> Void)?

    @ObservationIgnored private weak var session: TerminalSession?
    @ObservationIgnored private var plan: RunPlan?
    @ObservationIgnored private var runFile: URL?
    @ObservationIgnored private var output: [UInt8] = []
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    /// Printed after the command: an OSC sequence the terminal ignores, carrying the exit status.
    private static let markerPrefix = Array("\u{1B}]7777;".utf8)
    private static let maxCapture = 256 * 1024
    static let buildDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("UlnaRun", isDirectory: true)

    static func plan(for document: EditorDocument) -> RunPlan? {
        RunPlanner.plan(for: document.url, language: document.language, buildDirectory: buildDirectory)
    }

    func run(_ plan: RunPlan, file: URL, terminals: TerminalPanelModel, directory: URL?) {
        runFile = file
        checkTask?.cancel()
        phase = .checking
        checkTask = Task { [weak self] in
            let path = await LoginPath.shared.value()
            let problem = await ToolchainCheck.problem(for: plan, path: path)
            guard let self, !Task.isCancelled else { return }
            hasHomebrew = ToolchainCheck.hasHomebrew(path: path)
            if let problem {
                phase = .idle
                self.problem = problem
                return
            }
            start(plan, terminals: terminals, directory: directory)
        }
    }

    /// Stops the running program (Ctrl-C in the Run terminal).
    func stop() {
        checkTask?.cancel()
        if phase == .running { session?.send("\u{03}") }
        phase = .idle
    }

    /// Types a fix command into a fresh terminal, where the user can watch it and answer prompts.
    func runFix(_ command: String, terminals: TerminalPanelModel, directory: URL?) {
        problem = nil
        terminals.newTerminal(in: directory)
        terminals.run(command, in: directory)
    }

    private func start(_ plan: RunPlan, terminals: TerminalPanelModel, directory: URL?) {
        try? FileManager.default.createDirectory(at: Self.buildDirectory, withIntermediateDirectories: true)
        let session = terminals.runTerminal(in: directory)
        // A previous run still going (e.g. waiting for input): interrupt it first.
        if phase == .running, self.session === session { session.send("\u{03}") }
        self.session = session
        self.plan = plan
        if Preferences.clearBeforeRun { session.clear() }
        output.removeAll(keepingCapacity: true)
        session.onOutput = { [weak self] bytes in self?.received(bytes) }
        phase = .running
        terminals.run(plan.command + "; " + Self.reportStatus(in: session), in: directory)
    }

    /// The shell snippet that prints the exit-status marker. `printf` emits real escape bytes; the echoed command
    /// line only shows text. For POSIX-style shells it's a one-time function, so the visible command stays short.
    private static func reportStatus(in session: TerminalSession) -> String {
        let printf = #"printf '\033]7777;%d\007' $?"#
        guard ["zsh", "bash", "sh"].contains((TerminalSession.shell as NSString).lastPathComponent) else { return printf }
        if !session.hasRunHelper {
            session.hasRunHelper = true
            // Leading space keeps it out of shell history (zsh's HIST_IGNORE_SPACE, bash's ignorespace); `clear`
            // wipes it (and the login banner) so the Run terminal starts clean.
            session.send(" ulna_done() { \(printf); }; clear\n")
        }
        return "ulna_done"
    }

    private func received(_ bytes: ArraySlice<UInt8>) {
        guard phase == .running else { return }
        // Only the new bytes (plus room for a marker split across reads) can complete the marker.
        let searchFrom = max(0, output.count - Self.markerPrefix.count - 12)
        output.append(contentsOf: bytes)
        guard let status = exitStatus(from: searchFrom) else {
            if output.count > Self.maxCapture { output.removeFirst(output.count - Self.maxCapture) }
            return
        }
        phase = .idle
        session?.onOutput = nil
        // 130 = interrupted with Ctrl-C in the terminal: the user stopped it, not an error.
        guard status != 0, status != 130, let plan, let runFile else { return }
        let text = Self.outputBeforeMarker(output)
        if let problem = RunDiagnoser.diagnose(output: text, plan: plan) {
            self.problem = problem
            return
        }
        let location = RunErrorLocator.locate(output: text, runFile: runFile, directory: runFile.deletingLastPathComponent())
        onFailure?(RunFailure(file: runFile, status: status, location: location, lastLine: Self.lastLine(of: text)))
    }

    /// The run's own output: everything before the exit-status marker.
    private static func outputBeforeMarker(_ bytes: [UInt8]) -> String {
        let prefix = markerPrefix
        var end = bytes.count
        if bytes.count >= prefix.count {
            for index in stride(from: bytes.count - prefix.count, through: 0, by: -1)
            where bytes[index] == prefix[0] && Array(bytes[index..<index + prefix.count]) == prefix {
                end = index
                break
            }
        }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    private static func lastLine(of text: String) -> String? {
        RunDiagnoser.stripANSI(text)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
    }

    /// The exit status from the marker, once it has fully arrived.
    private func exitStatus(from start: Int) -> Int32? {
        let prefix = Self.markerPrefix
        guard output.count >= prefix.count else { return nil }
        var index = start
        while index <= output.count - prefix.count {
            if output[index] == prefix[0], Array(output[index..<index + prefix.count]) == prefix {
                var digits = ""
                for byte in output[(index + prefix.count)...] {
                    if byte == 0x07 { return Int32(digits) }
                    guard (0x30...0x39).contains(byte) else { return nil }
                    digits.append(Character(UnicodeScalar(byte)))
                }
                return nil
            }
            index += 1
        }
        return nil
    }
}

/// A run that ended with a non-zero status and no toolchain problem.
struct RunFailure {
    var file: URL
    var status: Int32
    var location: RunErrorLocation?
    var lastLine: String?

    /// What a status means beyond "failed": shells report death by signal N as 128 + N.
    var signalDescription: String? {
        switch status {
        case 134: "aborted"
        case 136: "floating-point exception"
        case 137: "killed"
        case 138: "bus error"
        case 139: "segmentation fault"
        default: nil
        }
    }
}
