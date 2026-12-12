import AppKit
import Observation
import SwiftTerm
import UlnaCore

/// One shell in a pseudo-terminal. The view lives as long as the session, so switching tabs or hiding the
/// panel never loses scrollback. A shell that exits only ends its own session.
@MainActor
@Observable
final class TerminalSession: Identifiable {
    let id = UUID()
    private(set) var title: String
    private(set) var hasExited = false
    /// The session Run reuses.
    var isRunTerminal = false
    /// Whether Run's `ulna_done` shell function has been defined in this shell.
    var hasRunHelper = false
    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored private let delegate: Delegate
    @ObservationIgnored var onExit: ((TerminalSession) -> Void)?
    /// Sees everything the shell prints (on the main thread), after the terminal has drawn it.
    @ObservationIgnored var onOutput: ((ArraySlice<UInt8>) -> Void)? {
        get { (view as? ObservedTerminalView)?.onOutput }
        set { (view as? ObservedTerminalView)?.onOutput = newValue }
    }

    init(directory: URL?, number: Int, title fixedTitle: String? = nil) {
        let shell = Self.shell
        title = fixedTitle ?? (shell as NSString).lastPathComponent
        self.fixedTitle = fixedTitle
        view = ObservedTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        delegate = Delegate()
        delegate.session = self
        view.processDelegate = delegate
        view.optionAsMetaKey = Preferences.optionAsMeta // off by default, like VS Code: Option types special characters
        view.setAccessibilityIdentifier("terminal.\(number)")
        TerminalAppearance.apply(to: view)

        let cwd = directory.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0.path : nil }
            ?? FileManager.default.homeDirectoryForCurrentUser.path
        // "-zsh" as argv[0] makes it a login shell, the way Terminal.app starts one.
        view.startProcess(
            executable: shell, args: [], environment: Self.environment(),
            execName: "-" + (shell as NSString).lastPathComponent, currentDirectory: cwd
        )
        Log.app.info("Terminal started: \(shell, privacy: .public) in \(cwd, privacy: .public)")
    }

    func send(_ text: String) {
        guard !hasExited else { return }
        view.send(txt: text)
    }

    /// Clears the screen and scrollback (⌘K), then lets the shell redraw its prompt.
    func clear() {
        view.getTerminal().resetToInitialState()
        view.needsDisplay = true
        send("\u{0C}")
    }

    func terminate() {
        guard !hasExited else { return }
        hasExited = true
        view.terminate()
    }

    fileprivate func processExited() {
        guard !hasExited else { return onExit?(self) ?? () }
        hasExited = true
        onExit?(self)
    }

    @ObservationIgnored private let fixedTitle: String?

    fileprivate func titleChanged(_ newTitle: String) {
        guard fixedTitle == nil else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { title = String(trimmed.prefix(40)) }
    }

    // MARK: - Environment

    static var shell: String {
        let candidate = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        if !candidate.isEmpty, FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        return "/bin/zsh"
    }

    /// The app's environment, cleaned of launch-only variables, plus what terminal programs expect.
    static func environment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key.hasPrefix("DYLD_") || key.hasPrefix("__XPC") || key.hasPrefix("OS_ACTIVITY")
            || key == "NSUnbufferedIO" || key.hasPrefix("XCODE") || key == "__CFBundleIdentifier" {
            env.removeValue(forKey: key)
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Ulna"
        env["TERM_PROGRAM_VERSION"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        if env["HOME"] == nil { env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path }
        if env["USER"] == nil { env["USER"] = NSUserName() }
        return env.map { "\($0.key)=\($0.value)" }
    }

    /// Receives SwiftTerm callbacks. They aren't marked as main-actor, so hop explicitly instead of assuming.
    private final class Delegate: LocalProcessTerminalViewDelegate {
        weak var session: TerminalSession?

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            Task { @MainActor [weak session] in session?.titleChanged(title) }
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            Task { @MainActor [weak session] in session?.processExited() }
        }
    }
}

/// A terminal view whose output can be watched (Run uses it to see exit codes and toolchain errors).
final class ObservedTerminalView: LocalProcessTerminalView {
    var onOutput: ((ArraySlice<UInt8>) -> Void)?

    // SwiftTerm delivers process output on the main queue (its default dispatch queue).
    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        // Never trap: if a future SwiftTerm delivered elsewhere, Run would only lose its error popup.
        guard let onOutput, Thread.isMainThread else { return }
        MainActor.assumeIsolated { onOutput(slice) }
    }
}

/// Terminal colours: the editor's background and text, and VS Code's ANSI palettes for light and dark.
@MainActor
enum TerminalAppearance {
    static func apply(to view: TerminalView) {
        let theme = EditorTheme.current()
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.nativeBackgroundColor = theme.background.usingColorSpace(.sRGB) ?? .textBackgroundColor
            view.nativeForegroundColor = theme.foreground.usingColorSpace(.sRGB) ?? .textColor
            view.caretColor = theme.cursor.usingColorSpace(.sRGB) ?? .textColor
            view.selectedTextBackgroundColor = theme.selection.usingColorSpace(.sRGB) ?? .selectedTextBackgroundColor
        }
        view.font = font(size: Preferences.terminalFontSize)
        view.installColors((isDark ? darkANSI : lightANSI).map(color))
    }

    /// A Nerd Font when one is installed (so prompt and `eza --icons` glyphs render), else the system monospace font.
    private static func font(size: CGFloat) -> NSFont {
        let families = NSFontManager.shared.availableFontFamilies
        let nerd = families.first { $0.contains("Nerd Font Mono") } ?? families.first { $0.hasSuffix(" NFM") }
        if let nerd, let font = NSFont(name: nerd, size: size) ?? NSFontManager.shared.font(
            withFamily: nerd, traits: [], weight: 5, size: size
        ) {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func color(_ hex: UInt32) -> SwiftTerm.Color {
        SwiftTerm.Color(
            red: UInt16((hex >> 16) & 0xFF) * 257, green: UInt16((hex >> 8) & 0xFF) * 257, blue: UInt16(hex & 0xFF) * 257
        )
    }

    private static let darkANSI: [UInt32] = [
        0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
        0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xE5E5E5,
    ]
    private static let lightANSI: [UInt32] = [
        0x000000, 0xCD3131, 0x00BC00, 0x949800, 0x0451A5, 0xBC05BC, 0x0598BC, 0x555555,
        0x666666, 0xCD3131, 0x14CE14, 0xB5BA00, 0x0451A5, 0xBC05BC, 0x0598BC, 0xA5A5A5,
    ]
}
