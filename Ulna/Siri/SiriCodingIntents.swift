import AppIntents
import Foundation
import UlnaCore
import UlnaLSP

/// Generates a context-aware code edit from natural language and previews it in an interactive Siri diff snippet.
struct VibeCodeEditIntent: AppIntent {
    static let title: LocalizedStringResource = "Vibe Code Edit"
    static let description = IntentDescription(
        "Generates or refactors code in the active editor or a chosen file using natural language, showing a diff preview before applying.",
        categoryName: "Coding",
        searchKeywords: ["vibe code", "refactor", "edit", "implement", "write code", "generate"]
    )
    static let supportedModes: IntentModes = .background

    @Parameter(
        title: "Instruction",
        description: "What code to write, refactor, or change."
    )
    var instruction: String

    @Parameter(
        title: "Target File",
        description: "Optional file in the workspace. Defaults to the currently active editor."
    )
    var targetFile: CodeFileEntity?

    static var parameterSummary: some ParameterSummary {
        When(\.$targetFile, .hasAnyValue) {
            Summary("Edit \(\.$targetFile): \(\.$instruction)")
        } otherwise: {
            Summary("Edit active code: \(\.$instruction)")
        }
    }

    init() {
        self.instruction = ""
    }

    init(instruction: String, targetFile: CodeFileEntity? = nil) {
        self.instruction = instruction
        self.targetFile = targetFile
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        var prompt = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if prompt.isEmpty {
            prompt = try await $instruction.requestValue("What code would you like to write or change?")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !prompt.isEmpty else {
            throw $instruction.needsValueError("Tell me what code you'd like to write or change.")
        }
        let context = try await IDEBridge.shared.gatherContext(for: targetFile?.fileURL)
        let generated = try await CodingAgentRouter.shared.proposeEdit(instruction: prompt, context: context)
        let applied = try await IDEBridge.shared.applyImmediate(
            context: context,
            edits: generated.edits,
            summary: generated.summary,
            explanation: generated.explanation
        )
        let dialog: IntentDialog = applied.proposedText == context.content
            ? "No changes were needed in \(context.fileURL.lastPathComponent)."
            : "Applied \(applied.summary) in \(context.fileURL.lastPathComponent)."
        return .result(
            dialog: dialog,
            view: SiriDiffSnippetView(proposal: applied)
        )
    }
}

/// Fetches active LSP/Extension diagnostics and proposes a targeted fix with a Siri diff preview.
struct FixActiveErrorsIntent: AppIntent {
    static let title: LocalizedStringResource = "Fix Active Errors"
    static let description = IntentDescription(
        "Inspects active compiler and linter diagnostics in Ulna and proposes a code fix with an interactive diff preview.",
        categoryName: "Diagnostics",
        searchKeywords: ["fix", "error", "warning", "bug", "diagnostic", "compiler"]
    )
    static let supportedModes: IntentModes = .background

    @Parameter(
        title: "File",
        description: "Optional file to inspect. Defaults to the active editor."
    )
    var targetFile: CodeFileEntity?

    @Parameter(
        title: "Diagnostic",
        description: "Specific error or warning to resolve."
    )
    var diagnostic: DiagnosticEntity?

    static var parameterSummary: some ParameterSummary {
        When(\.$diagnostic, .hasAnyValue) {
            Summary("Fix \(\.$diagnostic)")
        } otherwise: {
            When(\.$targetFile, .hasAnyValue) {
                Summary("Fix errors in \(\.$targetFile)")
            } otherwise: {
                Summary("Fix active errors in editor")
            }
        }
    }

    init() {}

    init(targetFile: CodeFileEntity? = nil, diagnostic: DiagnosticEntity? = nil) {
        self.targetFile = targetFile
        self.diagnostic = diagnostic
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let fileURL = diagnostic?.fileURL ?? targetFile?.fileURL
        let context = try await IDEBridge.shared.gatherContext(for: fileURL)

        let relevantDiagnostics: [Diagnostic]
        if let diagnostic {
            let lineIndex = max(0, diagnostic.lineNumber - 1)
            let matched = context.diagnostics.filter {
                $0.range.start.line == lineIndex && $0.message == diagnostic.message
            }
            relevantDiagnostics = matched.isEmpty
                ? [Diagnostic(
                    range: TextSpan(
                        start: TextPosition(line: lineIndex, character: max(0, diagnostic.column - 1)),
                        end: TextPosition(line: lineIndex, character: max(0, diagnostic.column - 1))
                    ),
                    severity: .error,
                    message: diagnostic.message,
                    source: diagnostic.source
                )]
                : matched
        } else {
            relevantDiagnostics = context.diagnostics
                .filter { $0.severity != .hint }
                .sorted {
                    if $0.severity != $1.severity { return $0.severity < $1.severity }
                    return $0.range.start < $1.range.start
                }
        }

        let generated: CodingAgentProposal
        let dialog: IntentDialog
        if relevantDiagnostics.isEmpty {
            guard !context.hasLanguageServer, diagnostic == nil else {
                throw IDEBridgeError.noDiagnosticsFound
            }
            generated = try await CodingAgentRouter.shared.proposeEdit(
                instruction: "Find and fix any syntax, compiler, or logic errors in this code.",
                context: context
            )
            dialog = "Fixed issues in \(context.fileURL.lastPathComponent)."
        } else {
            generated = try await CodingAgentRouter.shared.fixDiagnostics(relevantDiagnostics, context: context)
            let count = relevantDiagnostics.count
            let noun = count == 1 ? "issue" : "issues"
            dialog = "Fixed \(count) \(noun) in \(context.fileURL.lastPathComponent)."
        }

        let applied = try await IDEBridge.shared.applyImmediate(
            context: context,
            edits: generated.edits,
            summary: generated.summary,
            explanation: generated.explanation
        )
        if applied.proposedText == context.content {
            throw IDEBridgeError.noChangeProposed
        }
        return .result(
            dialog: dialog,
            view: SiriDiffSnippetView(proposal: applied)
        )
    }
}

/// Explains the currently selected code, enclosing symbol, or active file in plain language.
struct ExplainSelectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Explain Selected Code"
    static let description = IntentDescription(
        "Explains the currently selected code or active file in plain English.",
        categoryName: "Coding",
        searchKeywords: ["explain", "what does this do", "summarize", "understand", "code"]
    )
    static let supportedModes: IntentModes = .background

    @Parameter(
        title: "File",
        description: "Optional file to explain. Defaults to the active editor or selection."
    )
    var targetFile: CodeFileEntity?

    static var parameterSummary: some ParameterSummary {
        When(\.$targetFile, .hasAnyValue) {
            Summary("Explain \(\.$targetFile)")
        } otherwise: {
            Summary("Explain selected code")
        }
    }

    init() {}

    init(targetFile: CodeFileEntity? = nil) {
        self.targetFile = targetFile
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let context = try await IDEBridge.shared.gatherContext(for: targetFile?.fileURL)
        let explanation = try await CodingAgentRouter.shared.explain(context: context)
        let subtitle: String
        if !context.selectedText.isEmpty {
            subtitle = "Lines \(context.selection.start.line + 1)-\(context.selection.end.line + 1)"
        } else if let symbol = context.enclosingSymbol {
            subtitle = symbol.name
        } else {
            subtitle = context.languageID.displayName
        }

        return .result(
            dialog: "\(explanation)",
            view: SiriExplanationSnippetView(
                fileName: context.fileURL.lastPathComponent,
                subtitle: subtitle,
                explanation: explanation
            )
        )
    }
}

/// Triggers builds, tests, formatting, or terminal commands inside Ulna via natural language.
struct RunWorkspaceTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Workspace Task"
    static let description = IntentDescription(
        "Runs the active file, project tests, build commands, or a shell command in Ulna's integrated terminal.",
        categoryName: "Terminal & Run",
        searchKeywords: ["run", "build", "test", "compile", "terminal", "execute", "task"]
    )
    static let supportedModes: IntentModes = .background

    @Parameter(
        title: "Task or Command",
        description: "For example: run tests, build project, run file, format, or a shell command."
    )
    var task: String

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$task) in Ulna")
    }

    init() {
        self.task = "run"
    }

    init(task: String) {
        self.task = task
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let statusMessage = try await IDEBridge.shared.runWorkspaceTask(task)
        return .result(dialog: "\(statusMessage)")
    }
}

/// Opens a workspace file resolved through `CodeFileEntity` directly in Ulna.
struct OpenCodeFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Code File"
    static let description = IntentDescription(
        "Opens a workspace file in Ulna.",
        categoryName: "Navigation",
        searchKeywords: ["open", "switch", "file", "tab"]
    )
    static let supportedModes: IntentModes = .foreground(.dynamic)

    @Parameter(title: "File")
    var target: CodeFileEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)")
    }

    init() {}

    init(target: CodeFileEntity) {
        self.target = target
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard IDEBridge.shared.openFile(target.fileURL) != nil else {
            throw IDEBridgeError.noWorkspaceOpen
        }
        return .result(dialog: "Opened \(target.filename).")
    }
}
