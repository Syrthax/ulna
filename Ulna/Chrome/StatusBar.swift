import SwiftUI
import UlnaLSP

/// Floating glass pills at the bottom of the editor.
struct StatusBar: View {
    let document: EditorDocument
    let workspace: WorkspaceModel
    @State private var showProblems = false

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
            showProblems.toggle()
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
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel("\(errors) errors, \(warnings) warnings")
        .accessibilityIdentifier("status.problems")
        .popover(isPresented: $showProblems, arrowEdge: .top) {
            ProblemsList(diagnostics: diagnostics) { diagnostic in
                showProblems = false
                document.editor.goTo(line: diagnostic.range.start.line + 1, column: diagnostic.range.start.character + 1)
            }
        }
    }

    private func pill(_ text: String, id: String) -> some View {
        Text(text)
            .font(.caption)
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .glassEffect(.regular, in: .capsule)
            .accessibilityIdentifier(id)
    }
}

private struct ProblemsList: View {
    let diagnostics: [Diagnostic]
    let onSelect: (Diagnostic) -> Void

    var body: some View {
        Group {
            if diagnostics.isEmpty {
                Text("No problems in this file")
                    .foregroundStyle(.secondary)
                    .padding(20)
            } else {
                List(Array(diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                    Button {
                        onSelect(diagnostic)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: symbol(diagnostic.severity))
                                .foregroundStyle(color(diagnostic.severity))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(diagnostic.message).lineLimit(3)
                                Text("\(diagnostic.source ?? "") Ln \(diagnostic.range.start.line + 1)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: 460, height: min(CGFloat(diagnostics.count) * 52 + 16, 360))
            }
        }
    }

    private func symbol(_ severity: DiagnosticSeverity) -> String {
        switch severity {
        case .error: "xmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .information, .hint: "info.circle.fill"
        }
    }

    private func color(_ severity: DiagnosticSeverity) -> Color {
        switch severity {
        case .error: .red
        case .warning: .orange
        case .information, .hint: .blue
        }
    }
}
