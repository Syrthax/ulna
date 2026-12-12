import SwiftUI
import UlnaCore

/// Toolbar ▶︎ / ■: runs the active file, or stops the run in progress.
struct RunButton: View {
    let workspace: WorkspaceModel

    var body: some View {
        switch workspace.runner.phase {
        case .idle:
            Button("Run", systemImage: "play.fill") { workspace.runActiveFile() }
                .help(helpText)
                .disabled(!workspace.canRunActiveFile)
                .accessibilityIdentifier("toolbar.run")
        case .checking:
            Button("Checking Toolchain", systemImage: "hourglass") { workspace.runner.stop() }
                .help("Checking the compiler/interpreter is installed…")
                .symbolEffect(.pulse)
        case .running:
            Button("Stop", systemImage: "stop.fill") { workspace.runner.stop() }
                .help("Stop (⌘.)")
                .accessibilityIdentifier("toolbar.stop")
        }
    }

    private var helpText: String {
        guard let document = workspace.activeDocument else { return "Run File (⌘R)" }
        guard let plan = RunModel.plan(for: document) else {
            return "Ulna can’t run \(document.language.displayName) files"
        }
        return "\(plan.compiles ? "Compile and run" : "Run") \(document.name) (⌘R)"
    }
}

/// `ToolchainProblem` for `.sheet(item:)`.
struct IdentifiedProblem: Identifiable {
    let problem: ToolchainProblem
    var id: String { "\(problem.toolchain.kind.rawValue)-\(problem.reason)" }
}
