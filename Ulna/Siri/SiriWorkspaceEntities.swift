import AppIntents
import Foundation
import UlnaCore
import UlnaLSP

/// Represents an open or indexed source file in Ulna so Siri can resolve natural-language file references.
struct CodeFileEntity: AppEntity, Hashable, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Code File",
        numericFormat: "\(placeholder: .int) code files"
    )

    static let defaultQuery = CodeFileQuery()

    /// Standardized file path used as a stable entity identifier across queries and NSUserActivity.
    let id: String

    @Property(title: "File Name")
    var filename: String

    @Property(title: "Relative Path")
    var relativePath: String

    @Property(title: "Language")
    var languageID: String

    @Property(title: "Open in Editor")
    var isOpen: Bool

    @Property(title: "Has Unsaved Changes")
    var isDirty: Bool

    var fileURL: URL {
        URL(fileURLWithPath: id).standardizedFileURL
    }

    var displayRepresentation: DisplayRepresentation {
        let subtitle = relativePath == filename ? languageID : "\(relativePath) • \(languageID)"
        return DisplayRepresentation(
            title: "\(filename)",
            subtitle: "\(subtitle)",
            image: .init(systemName: isOpen ? "doc.text.fill" : "doc.text")
        )
    }

    init(url: URL, relativePath: String, languageID: LanguageID, isOpen: Bool, isDirty: Bool) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.filename = standardized.lastPathComponent
        self.relativePath = relativePath
        self.languageID = languageID.rawValue
        self.isOpen = isOpen
        self.isDirty = isDirty
    }

    static func == (lhs: CodeFileEntity, rhs: CodeFileEntity) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct CodeFileQuery: EntityStringQuery {
    func entities(for identifiers: [CodeFileEntity.ID]) async throws -> [CodeFileEntity] {
        await MainActor.run {
            let candidates = IDEBridge.shared.candidateFiles()
            let byPath = Dictionary(uniqueKeysWithValues: candidates.map { ($0.url.path, $0) })
            return identifiers.compactMap { path in
                if let entry = byPath[path] {
                    return CodeFileEntity(
                        url: entry.url,
                        relativePath: entry.workspace.relativePath(entry.url),
                        languageID: LanguageID.detect(for: entry.url),
                        isOpen: entry.isOpen,
                        isDirty: entry.isDirty
                    )
                }
                let url = URL(fileURLWithPath: path).standardizedFileURL
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return CodeFileEntity(
                    url: url,
                    relativePath: url.lastPathComponent,
                    languageID: LanguageID.detect(for: url),
                    isOpen: false,
                    isDirty: false
                )
            }
        }
    }

    func entities(matching string: String) async throws -> [CodeFileEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return try await suggestedEntities() }
        // Normalize spoken queries like "the auth controller" -> "authcontroller".
        let normalized = Self.normalizeSpokenQuery(query)
        return await MainActor.run {
            let candidates = IDEBridge.shared.candidateFiles()
            var scored: [(score: Int, entity: CodeFileEntity)] = []
            for entry in candidates {
                let rel = entry.workspace.relativePath(entry.url)
                let name = entry.url.lastPathComponent
                let matchScore = FuzzyMatcher.score(pattern: query, in: name)
                    ?? FuzzyMatcher.score(pattern: query, in: rel)
                    ?? FuzzyMatcher.score(pattern: normalized, in: name)
                    ?? FuzzyMatcher.score(pattern: normalized, in: rel)
                guard let baseScore = matchScore else { continue }
                let bonus = entry.isOpen ? 50 : 0
                let entity = CodeFileEntity(
                    url: entry.url,
                    relativePath: rel,
                    languageID: LanguageID.detect(for: entry.url),
                    isOpen: entry.isOpen,
                    isDirty: entry.isDirty
                )
                scored.append((baseScore + bonus, entity))
            }
            return scored
                .sorted { $0.score > $1.score }
                .prefix(15)
                .map(\.entity)
        }
    }

    func suggestedEntities() async throws -> [CodeFileEntity] {
        await MainActor.run {
            IDEBridge.shared.candidateFiles().prefix(15).map { entry in
                CodeFileEntity(
                    url: entry.url,
                    relativePath: entry.workspace.relativePath(entry.url),
                    languageID: LanguageID.detect(for: entry.url),
                    isOpen: entry.isOpen,
                    isDirty: entry.isDirty
                )
            }
        }
    }

    private static func normalizeSpokenQuery(_ query: String) -> String {
        let stopWords: Set<String> = ["the", "a", "an", "file", "open", "in", "code"]
        let parts = query.lowercased()
            .split { !$0.isLetter && !$0.isNumber && $0 != "." && $0 != "_" }
            .map(String.init)
            .filter { !stopWords.contains($0) }
        return parts.joined()
    }
}

/// Represents an active LSP or Extension Host diagnostic (error, warning, info) in Ulna.
struct DiagnosticEntity: AppEntity, Hashable, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(
        name: "Code Diagnostic",
        numericFormat: "\(placeholder: .int) diagnostics"
    )

    static let defaultQuery = DiagnosticQuery()

    let id: String

    @Property(title: "File Path")
    var filePath: String

    @Property(title: "File Name")
    var fileName: String

    @Property(title: "Line Number")
    var lineNumber: Int

    @Property(title: "Column")
    var column: Int

    @Property(title: "Message")
    var message: String

    @Property(title: "Severity")
    var severity: String

    @Property(title: "Source")
    var source: String?

    var fileURL: URL {
        URL(fileURLWithPath: filePath).standardizedFileURL
    }

    var displayRepresentation: DisplayRepresentation {
        let symbolName = severity == "Error" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill"
        return DisplayRepresentation(
            title: "\(fileName):\(lineNumber) — \(severity)",
            subtitle: "\(message)",
            image: .init(systemName: symbolName)
        )
    }

    init(problem: Problem) {
        self.id = problem.id
        self.filePath = problem.url.standardizedFileURL.path
        self.fileName = problem.url.lastPathComponent
        self.lineNumber = problem.diagnostic.range.start.line + 1
        self.column = problem.diagnostic.range.start.character + 1
        self.message = problem.diagnostic.message
        self.severity = Self.label(for: problem.diagnostic.severity)
        self.source = problem.diagnostic.source
    }

    private static func label(for severity: DiagnosticSeverity) -> String {
        switch severity {
        case .error: "Error"
        case .warning: "Warning"
        case .information: "Info"
        case .hint: "Hint"
        }
    }

    static func == (lhs: DiagnosticEntity, rhs: DiagnosticEntity) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct DiagnosticQuery: EntityStringQuery {
    func entities(for identifiers: [DiagnosticEntity.ID]) async throws -> [DiagnosticEntity] {
        await MainActor.run {
            let wanted = Set(identifiers)
            return IDEBridge.shared.allProblems()
                .map(\.problem)
                .filter { wanted.contains($0.id) }
                .map(DiagnosticEntity.init(problem:))
        }
    }

    func entities(matching string: String) async throws -> [DiagnosticEntity] {
        let needle = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if needle.isEmpty { return try await suggestedEntities() }
        return await MainActor.run {
            let all = IDEBridge.shared.allProblems().map(\.problem)
            return ProblemList.filter(all, query: needle)
                .prefix(20)
                .map(DiagnosticEntity.init(problem:))
        }
    }

    func suggestedEntities() async throws -> [DiagnosticEntity] {
        await MainActor.run {
            let activeURL = IDEBridge.shared.primaryWorkspace?.activeDocument?.url
            let all = IDEBridge.shared.allProblems().map(\.problem)
            let sorted = all.sorted { lhs, rhs in
                let lhsActive = lhs.url == activeURL ? 0 : 1
                let rhsActive = rhs.url == activeURL ? 0 : 1
                if lhsActive != rhsActive { return lhsActive < rhsActive }
                if lhs.diagnostic.severity != rhs.diagnostic.severity {
                    return lhs.diagnostic.severity < rhs.diagnostic.severity
                }
                return lhs.diagnostic.range.start < rhs.diagnostic.range.start
            }
            return sorted.prefix(20).map(DiagnosticEntity.init(problem:))
        }
    }
}
