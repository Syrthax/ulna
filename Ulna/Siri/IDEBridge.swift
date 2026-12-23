import AppKit
import Foundation
import UlnaCore
import UlnaHost
import UlnaLSP

/// Snapshot of the focused editor state used by Siri intents and LLM prompts.
struct EditorContextSnapshot: Sendable {
    var workspaceTitle: String
    var workspaceRoot: URL?
    var fileURL: URL
    var relativePath: String
    var languageID: LanguageID
    var content: String
    var selection: TextSpan
    var selectedText: String
    var cursor: TextPosition
    var symbols: [SymbolItem]
    var enclosingSymbol: SymbolItem?
    var diagnostics: [Diagnostic]
    var hasLanguageServer: Bool = false
    var hostContext: HostEditorContext?
}

/// One line inside a staged diff hunk for Siri snippet rendering.
struct DiffLinePreview: Identifiable, Sendable, Hashable {
    enum Kind: Sendable, Hashable { case context, added, removed }
    let id: Int
    let kind: Kind
    let text: String
}

/// A compact contiguous hunk of changes shown in `SiriDiffSnippetView`.
struct DiffHunkPreview: Identifiable, Sendable, Hashable {
    let id: Int
    let header: String
    let lines: [DiffLinePreview]
}

/// A proposed code edit staged for user confirmation inside the Siri UI before touching editor buffers.
struct ProposedEdit: Identifiable, Sendable {
    enum Status: Sendable, Equatable { case pending, applied, discarded, undone }

    let id: UUID
    let fileURL: URL
    let relativePath: String
    let summary: String
    let explanation: String
    let baselineText: String
    let proposedText: String
    let edits: [TextEdit]
    let hunks: [DiffHunkPreview]
    let addedLines: Int
    let removedLines: Int
    var status: Status = .pending
}

enum IDEBridgeError: LocalizedError, Sendable {
    case noWorkspaceOpen
    case noActiveFile
    case fileUnreadable(String)
    case proposalNotFound
    case applyFailed(String)
    case staleProposal(String)
    case noDiagnosticsFound
    case noRunnableTask(String)
    case noChangeProposed

    var errorDescription: String? {
        switch self {
        case .noWorkspaceOpen:
            return "Open a project folder or file in Ulna first."
        case .noActiveFile:
            return "No active code file is open in Ulna."
        case .fileUnreadable(let name):
            return "Could not read “\(name)”."
        case .proposalNotFound:
            return "That proposed edit has expired or was already handled."
        case .applyFailed(let file):
            return "Could not apply the edit to “\(file)”."
        case .staleProposal(let file):
            return "“\(file)” changed after this edit was proposed. Ask Siri again for a fresh fix."
        case .noDiagnosticsFound:
            return "There are no active compiler or linter errors to fix."
        case .noRunnableTask(let detail):
            return detail
        case .noChangeProposed:
            return "The model didn’t propose any change. Try again or pick a different provider in Settings → Intelligence."
        }
    }
}

/// Coordinates AppIntents with Ulna's active `WorkspaceModel`, `LanguageService`, and Node `ExtensionHostModel`.
@MainActor
final class IDEBridge {
    static let shared = IDEBridge()

    /// Most recent context pushed from `EditorContextActivity` (used when window focus shifts to Siri).
    private(set) var lastKnownActiveFileURL: URL?
    private(set) var lastKnownSelection: TextSpan?

    private var proposals: [UUID: ProposedEdit] = [:]

    private init() {}

    func recordOnScreenContext(fileURL: URL?, selection: TextSpan?) {
        lastKnownActiveFileURL = fileURL?.standardizedFileURL
        lastKnownSelection = selection
    }

    // MARK: - Workspace resolution

    var primaryWorkspace: WorkspaceModel? {
        let all = WorkspaceRegistry.shared.all
        if let key = NSApp.keyWindow ?? NSApp.mainWindow,
           let matched = all.first(where: { workspace in
               guard let activeURL = workspace.activeDocument?.url else { return false }
               return key.representedURL?.standardizedFileURL == activeURL || key.title == workspace.title
           }) {
            return matched
        }
        return all.first(where: { $0.activeDocument != nil }) ?? all.first
    }

    func workspace(containing fileURL: URL?) -> WorkspaceModel? {
        let all = WorkspaceRegistry.shared.all
        guard let target = fileURL?.standardizedFileURL else { return primaryWorkspace }
        if let openMatch = all.first(where: { workspace in
            workspace.documents.contains(where: { $0.url == target })
        }) {
            return openMatch
        }
        if let rootMatch = all.first(where: { workspace in
            guard let root = workspace.rootURL?.standardizedFileURL.path else { return false }
            return target.path.hasPrefix(root + "/") || target.path == root
        }) {
            return rootMatch
        }
        return primaryWorkspace
    }

    // MARK: - Files & Diagnostics Discovery

    func candidateFiles() -> [(workspace: WorkspaceModel, url: URL, isOpen: Bool, isDirty: Bool)] {
        var seen = Set<URL>()
        var results: [(WorkspaceModel, URL, Bool, Bool)] = []
        for workspace in WorkspaceRegistry.shared.all {
            let activeID = workspace.activeDocumentID
            let orderedDocs = workspace.documents.sorted { lhs, rhs in
                (lhs.id == activeID ? 0 : 1) < (rhs.id == activeID ? 0 : 1)
            }
            for doc in orderedDocs where seen.insert(doc.url).inserted {
                results.append((workspace, doc.url, true, doc.isDirty))
            }
            for url in workspace.fileIndex {
                let std = url.standardizedFileURL
                if seen.insert(std).inserted {
                    results.append((workspace, std, false, false))
                }
            }
        }
        return results
    }

    func allProblems() -> [(workspace: WorkspaceModel, problem: Problem)] {
        var items: [(WorkspaceModel, Problem)] = []
        for workspace in WorkspaceRegistry.shared.all {
            let collected = ProblemList.collect(workspace.allDiagnostics)
            for problem in collected {
                items.append((workspace, problem))
            }
        }
        return items
    }

    @discardableResult
    func openFile(_ url: URL) -> WorkspaceModel? {
        let target = url.standardizedFileURL
        guard let workspace = workspace(containing: target) else { return nil }
        workspace.open(target)
        NSApp.activate(ignoringOtherApps: true)
        return workspace
    }

    // MARK: - Context Endpoint (Phase 3.1)

    /// Gathers file text, selection range, LSP symbols, and merged LSP + Extension Host diagnostics.
    func gatherContext(for targetURL: URL? = nil) async throws -> EditorContextSnapshot {
        let (workspace, doc) = try resolveDocument(for: targetURL)
        let content = doc.text
        let (selection, selectedText) = currentSelection(in: doc, content: content)

        // Flush pending edits so symbols and diagnostics reflect the current buffer.
        await workspace.language?.flush(doc)
        let hasLanguageServer = (await workspace.language?.server(for: doc)) != nil
        if hasLanguageServer && workspace.diagnostics(for: doc).isEmpty {
            try? await Task.sleep(for: .milliseconds(150))
        }

        let symbols = await workspace.language?.documentSymbols(doc) ?? []
        let enclosing = Self.enclosingSymbol(at: selection.start, in: symbols)

        // Merge native LSP diagnostics with Extension Host `vscode.languages.getDiagnostics`.
        var diagnostics = workspace.diagnostics(for: doc)
        let hostDiagnostics = await workspace.extensionHost.bridgeDiagnostics(for: doc.url)[doc.url] ?? []
        for diag in hostDiagnostics where !diagnostics.contains(where: {
            $0.range == diag.range && $0.severity == diag.severity && $0.message == diag.message
        }) {
            diagnostics.append(diag)
        }
        diagnostics.sort { $0.range.start < $1.range.start }

        let hostContext = await workspace.extensionHost.bridgeContext()

        return EditorContextSnapshot(
            workspaceTitle: workspace.title,
            workspaceRoot: workspace.rootURL,
            fileURL: doc.url,
            relativePath: workspace.relativePath(doc.url),
            languageID: doc.language,
            content: content,
            selection: selection,
            selectedText: selectedText,
            cursor: doc.cursor,
            symbols: symbols,
            enclosingSymbol: enclosing,
            diagnostics: diagnostics,
            hasLanguageServer: hasLanguageServer,
            hostContext: hostContext
        )
    }

    private func resolveDocument(for targetURL: URL?) throws -> (WorkspaceModel, EditorDocument) {
        if let target = targetURL?.standardizedFileURL {
            guard let matched = workspace(containing: target) else {
                throw IDEBridgeError.noWorkspaceOpen
            }
            if let open = matched.documents.first(where: { $0.url == target }) {
                return (matched, open)
            }
            matched.open(target)
            guard let opened = matched.documents.first(where: { $0.url == target }) else {
                throw IDEBridgeError.noActiveFile
            }
            return (matched, opened)
        }

        let activeWorkspace = primaryWorkspace
        if let activeDoc = activeWorkspace?.activeDocument, let activeWorkspace {
            return (activeWorkspace, activeDoc)
        }
        if let remembered = lastKnownActiveFileURL,
           let openWorkspace = WorkspaceRegistry.shared.all.first(where: { candidate in
               candidate.documents.contains(where: { $0.url == remembered })
           }),
           let openDoc = openWorkspace.documents.first(where: { $0.url == remembered }) {
            return (openWorkspace, openDoc)
        }
        throw activeWorkspace != nil ? IDEBridgeError.noActiveFile : IDEBridgeError.noWorkspaceOpen
    }

    private func currentSelection(in doc: EditorDocument, content: String) -> (TextSpan, String) {
        if doc.hasEditor {
            let nsRange = doc.editor.textView.selectedRange()
            let index = doc.editor.lineIndex
            return (index.textSpan(of: nsRange), (doc.editor.text as NSString).ulnaSubstring(with: nsRange))
        }
        if let remembered = lastKnownSelection, doc.url == lastKnownActiveFileURL {
            let index = LineIndex(content)
            let nsRange = index.nsRange(of: remembered)
            return (remembered, (content as NSString).ulnaSubstring(with: nsRange))
        }
        return (TextSpan(start: doc.cursor, end: doc.cursor), "")
    }

    // MARK: - Edit Staging & Execution Endpoint (Phase 3.2)

    /// Stages a proposed edit and builds line-level diff hunks without modifying any open buffer or disk file.
    func stageProposal(
        context: EditorContextSnapshot,
        edits: [TextEdit],
        summary: String,
        explanation: String
    ) -> ProposedEdit {
        let proposedText = Self.applying(edits, to: context.content)
        let (hunks, added, removed) = Self.buildDiffHunks(old: context.content, new: proposedText)
        let proposal = ProposedEdit(
            id: UUID(),
            fileURL: context.fileURL,
            relativePath: context.relativePath,
            summary: summary,
            explanation: explanation,
            baselineText: context.content,
            proposedText: proposedText,
            edits: edits,
            hunks: hunks,
            addedLines: added,
            removedLines: removed
        )
        proposals[proposal.id] = proposal
        return proposal
    }

    func proposal(id: UUID) -> ProposedEdit? {
        proposals[id]
    }

    /// Stages and immediately applies an edit to the workspace buffer, preserving undo and opening the editor review bar.
    func applyImmediate(
        context: EditorContextSnapshot,
        edits: [TextEdit],
        summary: String,
        explanation: String
    ) async throws -> ProposedEdit {
        let staged = stageProposal(context: context, edits: edits, summary: summary, explanation: explanation)
        guard staged.proposedText != context.content else {
            return staged
        }
        return try await applyProposal(id: staged.id)
    }

    /// Applies an approved proposal directly through `WorkspaceModel.apply(_:)` (and falls back to extension host),
    /// preserving Ulna's undo stack, dirty state, inline review bar, and live LSP validation.
    func applyProposal(id: UUID) async throws -> ProposedEdit {
        guard var proposal = proposals[id], proposal.status == .pending else {
            throw IDEBridgeError.proposalNotFound
        }
        guard let workspace = workspace(containing: proposal.fileURL) else {
            throw IDEBridgeError.noWorkspaceOpen
        }
        if !workspace.documents.contains(where: { $0.url == proposal.fileURL }) {
            workspace.open(proposal.fileURL)
        }
        if let doc = workspace.documents.first(where: { $0.url == proposal.fileURL }),
           doc.text != proposal.baselineText {
            throw IDEBridgeError.staleProposal(proposal.fileURL.lastPathComponent)
        }
        let wsEdit = WorkspaceEdit(changes: [proposal.fileURL: proposal.edits], order: [proposal.fileURL])
        let applied = workspace.apply(wsEdit)
        guard applied else {
            throw IDEBridgeError.applyFailed(proposal.fileURL.lastPathComponent)
        }
        if let doc = workspace.documents.first(where: { $0.url == proposal.fileURL }) {
            if doc.hasEditor {
                doc.editor.beginReview(base: proposal.baselineText, label: "by Siri")
            }
            await workspace.language?.flush(doc)
        }
        workspace.say("Applied Siri Edit", proposal.summary, symbol: "sparkles", tint: .green)
        proposal.status = .applied
        proposals[id] = proposal
        return proposal
    }

    /// Reverts a previously applied Siri edit back to its baseline text.
    func undoProposal(id: UUID) async throws -> ProposedEdit {
        guard var proposal = proposals[id], proposal.status == .applied else {
            throw IDEBridgeError.proposalNotFound
        }
        guard let workspace = workspace(containing: proposal.fileURL) else {
            throw IDEBridgeError.noWorkspaceOpen
        }
        if !workspace.documents.contains(where: { $0.url == proposal.fileURL }) {
            workspace.open(proposal.fileURL)
        }
        if let doc = workspace.documents.first(where: { $0.url == proposal.fileURL }) {
            if doc.hasEditor, doc.editor.isReviewing, doc.editor.reviewBase == proposal.baselineText {
                doc.editor.undoReview()
            } else {
                let index = LineIndex(doc.text)
                let lastLine = max(index.lineCount - 1, 0)
                let lastRange = index.contentRange(ofLine: lastLine)
                let endPos = index.position(at: lastRange.location + lastRange.length)
                let fullSpan = TextSpan(start: TextPosition(line: 0, character: 0), end: endPos)
                let revertEdit = WorkspaceEdit(
                    changes: [proposal.fileURL: [TextEdit(range: fullSpan, newText: proposal.baselineText)]],
                    order: [proposal.fileURL]
                )
                guard workspace.apply(revertEdit) else {
                    throw IDEBridgeError.applyFailed(proposal.fileURL.lastPathComponent)
                }
            }
            await workspace.language?.flush(doc)
        }
        workspace.say("Undid Siri Edit", proposal.summary, symbol: "arrow.uturn.backward", tint: .orange)
        proposal.status = .undone
        proposals[id] = proposal
        return proposal
    }

    func discardProposal(id: UUID) throws -> ProposedEdit {
        guard var proposal = proposals[id] else {
            throw IDEBridgeError.proposalNotFound
        }
        proposal.status = .discarded
        proposals[id] = proposal
        return proposal
    }

    // MARK: - In-app "Fix Errors with AI"

    private var isFixing = false

    /// ⌘⌥E / menu / palette: fixes the active file's errors with the configured model and opens the review bar.
    func fixActiveErrors(in workspace: WorkspaceModel) async {
        guard !isFixing, let doc = workspace.activeDocument else { return }
        isFixing = true
        defer { isFixing = false }
        workspace.say("Fixing with AI…", doc.name, symbol: "sparkles", tint: .purple)
        do {
            let context = try await gatherContext(for: doc.url)
            let errors = context.diagnostics
                .filter { $0.severity == .error }
                .sorted { $0.range.start < $1.range.start }
            let diagnostics = errors.isEmpty ? context.diagnostics.filter { $0.severity != .hint } : errors
            guard !diagnostics.isEmpty else {
                workspace.say("No errors to fix", doc.name, symbol: "checkmark.circle.fill", tint: .green)
                return
            }
            let generated = try await CodingAgentRouter.shared.fixDiagnostics(diagnostics, context: context)
            let applied = try await applyImmediate(
                context: context, edits: generated.edits, summary: generated.summary, explanation: generated.explanation
            )
            if applied.proposedText == context.content {
                workspace.say("No change proposed", "The model didn’t change anything.", symbol: "info.circle.fill", tint: .orange)
            }
        } catch {
            workspace.say("Couldn’t fix with AI", error.localizedDescription, symbol: "exclamationmark.triangle.fill", tint: .red)
        }
    }

    // MARK: - Task Execution

    func runWorkspaceTask(_ taskQuery: String) async throws -> String {
        guard let workspace = primaryWorkspace else {
            throw IDEBridgeError.noWorkspaceOpen
        }
        let normalized = taskQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = normalized.lowercased()
        let directory = workspace.rootURL ?? workspace.activeDocument?.url.deletingLastPathComponent()

        if lower.isEmpty || lower == "run" || lower.contains("run file") || lower.contains("current file") {
            guard let doc = workspace.activeDocument else { throw IDEBridgeError.noActiveFile }
            guard RunModel.plan(for: doc) != nil else {
                throw IDEBridgeError.noRunnableTask("Ulna doesn't have a runner for \(doc.language.displayName) files.")
            }
            workspace.runActiveFile()
            return "Running \(doc.name) in Ulna's Run terminal."
        }

        if lower == "stop" || lower.contains("stop run") {
            workspace.runner.stop()
            return "Stopped the active run."
        }

        if lower.contains("format") {
            guard let doc = workspace.activeDocument else { throw IDEBridgeError.noActiveFile }
            let didFormat = await workspace.formatDocument(doc)
            return didFormat ? "Formatted \(doc.name)." : "No formatter was available for \(doc.name)."
        }

        let command: String
        if let inferred = Self.inferProjectCommand(for: lower, root: workspace.rootURL) {
            command = inferred
        } else {
            command = normalized
        }
        workspace.terminals.run(command, in: directory)
        return "Running “\(command)” in the integrated terminal."
    }

    private static func inferProjectCommand(for query: String, root: URL?) -> String? {
        let fileManager = FileManager.default
        let hasFile: (String) -> Bool = { name in
            guard let root else { return false }
            return fileManager.fileExists(atPath: root.appendingPathComponent(name).path)
        }
        let isTest = query == "test" || query == "tests" || query.contains("run test")
        let isBuild = query == "build" || query.contains("build project") || query.contains("compile")
        guard isTest || isBuild else { return nil }

        if hasFile("Package.swift") { return isTest ? "swift test" : "swift build" }
        if hasFile("project.yml") || hasFile("Ulna.xcodeproj") {
            return isTest ? "xcodebuild test" : "xcodebuild build"
        }
        if hasFile("package.json") { return isTest ? "npm test" : "npm run build" }
        if hasFile("Cargo.toml") { return isTest ? "cargo test" : "cargo build" }
        if hasFile("go.mod") { return isTest ? "go test ./..." : "go build ./..." }
        if hasFile("pyproject.toml") || hasFile("pytest.ini") { return isTest ? "pytest" : nil }
        return nil
    }

    // MARK: - Helpers

    private static func enclosingSymbol(at position: TextPosition, in symbols: [SymbolItem]) -> SymbolItem? {
        let candidates = symbols.filter { $0.position <= position }
        return candidates.last
    }

    static func applying(_ edits: [TextEdit], to original: String) -> String {
        let index = LineIndex(original)
        let mutable = NSMutableString(string: original)
        let prepared = edits
            .map { (range: index.clamp(index.nsRange(of: $0.range)), text: $0.newText) }
            .sorted { $0.range.location > $1.range.location }
        for edit in prepared {
            mutable.replaceCharacters(in: edit.range, with: edit.text)
        }
        return mutable as String
    }

    static func buildDiffHunks(old: String, new: String) -> ([DiffHunkPreview], Int, Int) {
        let oldLines = LineDiff.split(old)
        let newLines = LineDiff.split(new)
        let regions = LineDiff.regions(oldLines: oldLines, newLines: newLines)
        var added = 0
        var removed = 0
        var hunks: [DiffHunkPreview] = []
        var lineID = 0

        for (index, region) in regions.prefix(6).enumerated() {
            added += region.lines.count
            removed += region.removedCount
            var lines: [DiffLinePreview] = []

            let contextBefore = max(0, region.lines.lowerBound - 1)
            if contextBefore < region.lines.lowerBound, newLines.indices.contains(contextBefore) {
                lines.append(DiffLinePreview(id: lineID, kind: .context, text: newLines[contextBefore]))
                lineID += 1
            }
            for oldLine in region.oldLines.prefix(8) {
                lines.append(DiffLinePreview(id: lineID, kind: .removed, text: oldLine))
                lineID += 1
            }
            for newIdx in region.lines.prefix(10) where newLines.indices.contains(newIdx) {
                lines.append(DiffLinePreview(id: lineID, kind: .added, text: newLines[newIdx]))
                lineID += 1
            }
            let header = "Line \(region.lines.lowerBound + 1)"
            hunks.append(DiffHunkPreview(id: index, header: header, lines: lines))
        }
        // Count any remaining regions beyond the preview cap.
        for region in regions.dropFirst(6) {
            added += region.lines.count
            removed += region.removedCount
        }
        return (hunks, added, removed)
    }
}
