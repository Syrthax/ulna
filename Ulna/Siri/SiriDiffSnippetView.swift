import AppIntents
import SwiftUI

/// Compact interactive Siri snippet displaying a staged diff preview with Apply / Discard actions.
struct SiriDiffSnippetView: View {
    let proposal: ProposedEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !proposal.explanation.isEmpty {
                Text(proposal.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            diffPreview
            footerActions
        }
        .padding(12)
        .frame(maxWidth: 440, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(proposal.fileURL.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                Text(proposal.relativePath)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            HStack(spacing: 6) {
                if proposal.addedLines > 0 {
                    Text("+\(proposal.addedLines)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.green)
                }
                if proposal.removedLines > 0 {
                    Text("-\(proposal.removedLines)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.quaternary, in: .capsule)
        }
    }

    private var diffPreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            if proposal.hunks.isEmpty {
                Text("No textual differences detected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
            } else {
                ForEach(proposal.hunks.prefix(3)) { hunk in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hunk.header)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.top, 4)
                        ForEach(hunk.lines.prefix(12)) { line in
                            diffLineRow(line)
                        }
                    }
                    .padding(.bottom, 4)
                    .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 8))
                }
            }
        }
    }

    private func diffLineRow(_ line: DiffLinePreview) -> some View {
        let prefix: String
        let tint: Color
        let fill: Color
        switch line.kind {
        case .added:
            prefix = "+"
            tint = .green
            fill = .green.opacity(0.14)
        case .removed:
            prefix = "-"
            tint = .red
            fill = .red.opacity(0.14)
        case .context:
            prefix = " "
            tint = .secondary
            fill = .clear
        }

        return HStack(spacing: 6) {
            Text(prefix)
                .foregroundStyle(tint)
                .frame(width: 10, alignment: .center)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(line.kind == .context ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 6)
        .padding(.vertical, 1.5)
        .background(fill)
    }

    @ViewBuilder
    private var footerActions: some View {
        switch proposal.status {
        case .pending:
            HStack(spacing: 8) {
                Button(
                    "Discard",
                    systemImage: "xmark",
                    role: .destructive,
                    intent: DiscardProposedEditIntent(proposalID: proposal.id.uuidString)
                )
                .buttonStyle(.bordered)
                Spacer()
                Button(
                    "Apply Edit",
                    systemImage: "checkmark",
                    intent: ApplyProposedEditIntent(proposalID: proposal.id.uuidString)
                )
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        case .applied:
            HStack(spacing: 8) {
                Label("Applied to \(proposal.fileURL.lastPathComponent)", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                Spacer()
                Button(
                    "Undo",
                    systemImage: "arrow.uturn.backward",
                    role: .destructive,
                    intent: UndoAppliedEditIntent(proposalID: proposal.id.uuidString)
                )
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        case .discarded:
            Label("Edit discarded", systemImage: "xmark.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        case .undone:
            Label("Undid changes in \(proposal.fileURL.lastPathComponent)", systemImage: "arrow.uturn.backward.circle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

/// Compact Siri snippet for `ExplainSelectionIntent`.
struct SiriExplanationSnippetView: View {
    let fileName: String
    let subtitle: String
    let explanation: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "text.alignleft")
                    .foregroundStyle(.tint)
                Text(fileName)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(explanation)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: 440, alignment: .leading)
    }
}

// MARK: - Interactive Snippet Confirmation Intents

struct ApplyProposedEditIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Proposed Code Edit"
    static let description = IntentDescription("Applies a previously staged Siri code edit through Ulna's WorkspaceEdit bridge.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Proposal ID")
    var proposalID: String

    init() {
        self.proposalID = ""
    }

    init(proposalID: String) {
        self.proposalID = proposalID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        guard let uuid = UUID(uuidString: proposalID) else {
            throw IDEBridgeError.proposalNotFound
        }
        let applied = try await IDEBridge.shared.applyProposal(id: uuid)
        return .result(
            dialog: "Applied changes to \(applied.fileURL.lastPathComponent).",
            view: SiriDiffSnippetView(proposal: applied)
        )
    }
}

struct DiscardProposedEditIntent: AppIntent {
    static let title: LocalizedStringResource = "Discard Proposed Code Edit"
    static let description = IntentDescription("Discards a staged Siri code edit without modifying the open editor.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Proposal ID")
    var proposalID: String

    init() {
        self.proposalID = ""
    }

    init(proposalID: String) {
        self.proposalID = proposalID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        guard let uuid = UUID(uuidString: proposalID) else {
            throw IDEBridgeError.proposalNotFound
        }
        let discarded = try IDEBridge.shared.discardProposal(id: uuid)
        return .result(
            dialog: "Discarded proposed edit for \(discarded.fileURL.lastPathComponent).",
            view: SiriDiffSnippetView(proposal: discarded)
        )
    }
}

struct UndoAppliedEditIntent: AppIntent {
    static let title: LocalizedStringResource = "Undo Applied Code Edit"
    static let description = IntentDescription("Reverts a Siri code edit that was just applied to the editor.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Proposal ID")
    var proposalID: String

    init() {
        self.proposalID = ""
    }

    init(proposalID: String) {
        self.proposalID = proposalID
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        guard let uuid = UUID(uuidString: proposalID) else {
            throw IDEBridgeError.proposalNotFound
        }
        let undone = try await IDEBridge.shared.undoProposal(id: uuid)
        return .result(
            dialog: "Undid changes in \(undone.fileURL.lastPathComponent).",
            view: SiriDiffSnippetView(proposal: undone)
        )
    }
}
