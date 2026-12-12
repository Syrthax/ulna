import SwiftUI
import UlnaLSP

/// Floating glass pills at the bottom of the editor.
struct StatusBar: View {
    let document: EditorDocument
    let workspace: WorkspaceModel
    private var diagnostics: [Diagnostic] { workspace.diagnostics(for: document) }

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                problemsPill
                if let message = workspace.language?.lastMessage {
                    pill(message, id: "status.message")
                        .lineLimit(1)
                        .frame(maxWidth: 360)
                        .onTapGesture { workspace.language?.lastMessage = nil }
                }
                ForEach(workspace.extensionHost.visibleStatusItems) { item in
                    pill(item.text.replacingOccurrences(of: "$(", with: "(").replacingOccurrences(of: #"\([a-z0-9-]+\)\s*"#, with: "", options: .regularExpression), id: "status.ext.\(item.id)")
                        .help(item.tooltip ?? "")
                        .onTapGesture { if let command = item.command { workspace.extensionHost.run(command) } }
                }
                Spacer()
                pill("Ln \(document.cursor.line + 1), Col \(document.cursor.character + 1)", id: "status.cursor")
                pill(document.encoding == .utf8 ? "UTF-8" : "Latin-1", id: "status.encoding")
                pill(document.lineEnding.label, id: "status.lineEnding")
                pill(languageLabel, id: "status.language")
                    .help(workspace.language?.status[document.language] ?? "")
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    private var languageLabel: String {
        guard let status = workspace.language?.status[document.language] else { return document.language.displayName }
        return "\(document.language.displayName) · \(status)"
    }

    private var problemsPill: some View {
        let errors = diagnostics.filter { $0.severity == .error }.count
        let warnings = diagnostics.filter { $0.severity == .warning }.count
        return Button {
            workspace.showProblems.toggle()
        } label: {
            HStack(spacing: 8) {
                Label("\(errors)", systemImage: "xmark.circle")
                    .foregroundStyle(errors > 0 ? Color.red : Color.secondary)
                Label("\(warnings)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(warnings > 0 ? Color.orange : Color.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .ulnaGlassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("\(errors) errors, \(warnings) warnings")
        .accessibilityHint("Shows or hides the Problems panel")
        .accessibilityIdentifier("status.problems")
        .help("Problems (⇧⌘M)")
    }

    private func pill(_ text: String, id: String) -> some View {
        Text(text)
            .font(.caption)
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .ulnaGlassEffect(.regular, in: .capsule)
            .accessibilityIdentifier(id)
    }
}
