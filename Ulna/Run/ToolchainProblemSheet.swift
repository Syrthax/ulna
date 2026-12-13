import AppKit
import SwiftUI
import UlnaCore

/// "Go isn't installed" / "Java may be out of date", with the command that fixes it and a one-click Copy.
struct ToolchainProblemSheet: View {
    let problem: ToolchainProblem
    let hasHomebrew: Bool
    let onRunInTerminal: (String) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: isMissing ? "shippingbox.and.arrow.backward" : "arrow.triangle.2.circlepath")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.orange)
                    .frame(width: 40, height: 40)
                    .ulnaGlassEffect(.regular.tint(.orange.opacity(0.18)), in: .rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let evidence = problem.evidence, !evidence.isEmpty {
                Text(evidence)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            }

            if commands.isEmpty {
                Text("Install \(problem.toolchain.name) and make sure it’s on your PATH, then run again.")
                    .font(.callout)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(commands.enumerated()), id: \.offset) { _, step in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            CommandRow(command: step.command)
                        }
                    }
                }
                Text("Run it in Terminal, then press Run again. You may need to open a new terminal for PATH changes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Close", action: onDismiss)
                    .keyboardShortcut(.cancelAction)
                    .ulnaHoverLift()
                if let first = commands.first {
                    Button("Run in Terminal") { onRunInTerminal(first.command) }
                        .keyboardShortcut(.defaultAction)
                        .help("Types the command into a new integrated terminal")
                        .ulnaHoverLift()
                }
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var isMissing: Bool {
        if case .missing = problem.reason { return true }
        return false
    }

    private var title: String {
        switch problem.reason {
        case .missing(let tool) where problem.toolchain.kind == .commandLineTools && tool == "xcode-select":
            "The Xcode Command Line Tools aren’t installed"
        case .missing(let tool) where problem.toolchain.tools.isEmpty || problem.toolchain.tools.contains(tool):
            "\(problem.toolchain.name) isn’t installed"
        case .missing(let tool):
            "“\(tool)” isn’t installed"
        case .outdated:
            "\(problem.toolchain.name) looks out of date"
        }
    }

    private var message: String {
        switch problem.reason {
        case .missing:
            "Ulna couldn’t find it on your PATH, so this file can’t be compiled or run yet. Install it with:"
        case .outdated:
            "The run failed with an error that older versions give for this kind of file. Update it with:"
        }
    }

    private var commands: [(label: String, command: String)] {
        guard let fix = problem.fixCommand else { return [] }
        if problem.toolchain.usesHomebrew && !hasHomebrew {
            return [("1. Install Homebrew", Toolchain.homebrewInstall), ("2. Then install \(problem.toolchain.name)", fix)]
        }
        return [(isMissing ? "Install" : "Update", fix)]
    }
}

/// A command in monospace with a Copy button that confirms with a checkmark.
private struct CommandRow: View {
    let command: String
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                resetTask?.cancel()
                resetTask = Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    if !Task.isCancelled { copied = false }
                }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
                    .frame(minWidth: 64)
            }
            .buttonStyle(.glass)
            .ulnaHoverLift()
            .help("Copy command")
            .accessibilityIdentifier("toolchain.copy")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
    }
}
