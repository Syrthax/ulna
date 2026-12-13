import SwiftUI
import UlnaCore
import UlnaLSP

/// Every problem in the open files, from language servers and extensions, in a panel under the editor (⇧⌘M).
struct ProblemsPanel: View {
    let workspace: WorkspaceModel
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var currentFileOnly = false

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", errors = "Errors", warnings = "Warnings"
        var id: String { rawValue }
    }

    private var everything: [Problem] {
        // Reading the revision makes the panel refresh when an extension publishes.
        _ = workspace.extensionHost.diagnosticsRevision
        return ProblemList.collect(workspace.allDiagnostics)
    }

    private var shown: [Problem] {
        let severities: Set<DiagnosticSeverity>? = switch filter {
        case .all: nil
        case .errors: [.error]
        case .warnings: [.warning]
        }
        return ProblemList.filter(
            everything, severities: severities, file: currentFileOnly ? workspace.activeDocument?.url : nil, query: query
        )
    }

    var body: some View {
        let problems = shown
        VStack(spacing: 0) {
            header(counts: ProblemList.counts(everything))
            Divider().opacity(0.4)
            if problems.isEmpty {
                ContentUnavailableView(
                    everything.isEmpty ? "No Problems" : "No Matches", systemImage: everything.isEmpty ? "checkmark.circle" : "magnifyingglass",
                    description: Text(everything.isEmpty ? "Language servers haven’t reported anything." : "Nothing matches the filter.")
                )
            } else {
                List(problems) { problem in
                    row(problem)
                }
                .listStyle(.plain)
            }
        }
        .frame(height: 230)
        .background(.background)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Problems")
        .accessibilityIdentifier("problems.panel")
    }

    private func header(counts: ProblemCounts) -> some View {
        HStack(spacing: 10) {
            Text("Problems").font(.headline)
            Label("\(counts.errors)", systemImage: "xmark.circle.fill").foregroundStyle(.red)
                .accessibilityLabel("\(counts.errors) errors")
            Label("\(counts.warnings)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                .accessibilityLabel("\(counts.warnings) warnings")
            Picker("Show", selection: $filter) {
                ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 210)
            Toggle("This File", isOn: $currentFileOnly)
                .toggleStyle(.checkbox)
                .disabled(workspace.activeDocument == nil)
            TextField("Filter", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
            Spacer()
            Button("Close Problems", systemImage: "xmark") { workspace.showProblems = false }
                .labelStyle(.iconOnly)
                .buttonStyle(.ulnaIcon())
                .help("Close (⇧⌘M)")
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func row(_ problem: Problem) -> some View {
        let diagnostic = problem.diagnostic
        return Button {
            workspace.reveal(problem.url, at: diagnostic.range.start)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol(diagnostic.severity)).foregroundStyle(color(diagnostic.severity))
                Text(diagnostic.message).lineLimit(2)
                if let source = diagnostic.source {
                    Text(source + (diagnostic.code.map { " (\($0))" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("\(problem.url.lastPathComponent) [\(diagnostic.range.start.line + 1), \(diagnostic.range.start.character + 1)]")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.ulnaHover)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ProblemList.spoken(problem))
        .accessibilityHint("Opens the file at this problem")
        .contextMenu {
            Button("Copy Message") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(diagnostic.message, forType: .string)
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
