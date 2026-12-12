import Foundation
import UlnaCore

/// One diagnostic with the file it belongs to, for the Problems panel.
public struct Problem: Identifiable, Hashable, Sendable {
    public let url: URL
    public let diagnostic: Diagnostic
    public var id: String {
        "\(url.path)#\(diagnostic.range.start.line):\(diagnostic.range.start.character):\(diagnostic.severity.rawValue):\(diagnostic.source ?? ""):\(diagnostic.message)"
    }

    public init(url: URL, diagnostic: Diagnostic) {
        self.url = url
        self.diagnostic = diagnostic
    }
}

public struct ProblemCounts: Sendable, Equatable {
    public var errors = 0
    public var warnings = 0
    public var others = 0
    public init() {}
    public var total: Int { errors + warnings + others }
}

public enum ProblemList {
    /// Every diagnostic of every file, files in path order and problems in position order. Hints are the editor's
    /// faded "unused" marks, not problems, so they are left out.
    public static func collect(_ byFile: [URL: [Diagnostic]]) -> [Problem] {
        byFile
            .sorted { $0.key.path.localizedStandardCompare($1.key.path) == .orderedAscending }
            .flatMap { url, items in
                items.filter { $0.severity != .hint }
                    .sorted { $0.range.start < $1.range.start }
                    .map { Problem(url: url, diagnostic: $0) }
            }
    }

    /// `severities` nil means all; `file` limits to one file; `query` matches message, source, code and file name.
    public static func filter(_ problems: [Problem], severities: Set<DiagnosticSeverity>? = nil, file: URL? = nil, query: String = "") -> [Problem] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return problems.filter { problem in
            if let severities, !severities.contains(problem.diagnostic.severity) { return false }
            if let file, problem.url != file { return false }
            guard !needle.isEmpty else { return true }
            let diagnostic = problem.diagnostic
            return [diagnostic.message, diagnostic.source ?? "", diagnostic.code ?? "", problem.url.lastPathComponent]
                .contains { $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    public static func counts(_ problems: [Problem]) -> ProblemCounts {
        var counts = ProblemCounts()
        for problem in problems {
            switch problem.diagnostic.severity {
            case .error: counts.errors += 1
            case .warning: counts.warnings += 1
            case .information, .hint: counts.others += 1
            }
        }
        return counts
    }

    /// What VoiceOver says for a problem row.
    public static func spoken(_ problem: Problem) -> String {
        let severity: String = switch problem.diagnostic.severity {
        case .error: "Error"
        case .warning: "Warning"
        case .information: "Information"
        case .hint: "Hint"
        }
        let position = problem.diagnostic.range.start
        return "\(severity): \(problem.diagnostic.message). \(problem.url.lastPathComponent), line \(position.line + 1), column \(position.character + 1)"
    }
}
