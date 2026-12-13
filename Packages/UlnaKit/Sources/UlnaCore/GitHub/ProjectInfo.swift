import Foundation

/// Where Ulna lives on GitHub, plus the small pieces of GitHub's public API the Settings pages show.
public enum ProjectLinks {
    public static let slug = "Syrthax/ulna"
    public static let repository = URL(string: "https://github.com/Syrthax/ulna")!
    public static let releases = URL(string: "https://github.com/Syrthax/ulna/releases")!
    public static let latestRelease = URL(string: "https://github.com/Syrthax/ulna/releases/latest")!
    public static let issues = URL(string: "https://github.com/Syrthax/ulna/issues")!
    public static let pullRequests = URL(string: "https://github.com/Syrthax/ulna/pulls")!
    public static let license = URL(string: "https://github.com/Syrthax/ulna/blob/main/LICENSE")!
    public static let thirdPartyNotices = URL(string: "https://github.com/Syrthax/ulna/blob/main/THIRD_PARTY_NOTICES.md")!
    public static let apiRepository = URL(string: "https://api.github.com/repos/Syrthax/ulna")!
    public static let apiLatestRelease = URL(string: "https://api.github.com/repos/Syrthax/ulna/releases/latest")!

    /// A new-issue page prefilled with the app and macOS versions (no other machine details).
    public static func newIssueURL(version: String, build: String, osVersion: String) -> URL? {
        let body = "**Ulna** \(version) (\(build))\n**macOS** \(osVersion)\n\n**What happened**\n\n"
        var components = URLComponents(string: "https://github.com/Syrthax/ulna/issues/new")
        components?.queryItems = [URLQueryItem(name: "body", value: body)]
        return components?.url
    }
}

public struct GitHubReleaseInfo: Codable, Equatable, Sendable {
    public var tagName: String
    public var name: String?
    public var body: String?
    public var publishedAt: Date?
    public var htmlURL: URL?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name", name, body, publishedAt = "published_at", htmlURL = "html_url"
    }

    public static func decode(_ data: Data) throws -> GitHubReleaseInfo {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(GitHubReleaseInfo.self, from: data)
    }
}

public struct GitHubRepositoryInfo: Codable, Equatable, Sendable {
    public var description: String?
    public var stars: Int
    public var forks: Int
    public var openIssues: Int
    public var licenseName: String?

    enum CodingKeys: String, CodingKey {
        case description, stars = "stargazers_count", forks = "forks_count", openIssues = "open_issues_count", license
    }

    struct License: Codable { var spdxId: String?; var name: String?
        enum CodingKeys: String, CodingKey { case spdxId = "spdx_id", name }
    }

    public init(description: String?, stars: Int, forks: Int, openIssues: Int, licenseName: String?) {
        self.description = description
        self.stars = stars
        self.forks = forks
        self.openIssues = openIssues
        self.licenseName = licenseName
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        description = try box.decodeIfPresent(String.self, forKey: .description)
        stars = try box.decodeIfPresent(Int.self, forKey: .stars) ?? 0
        forks = try box.decodeIfPresent(Int.self, forKey: .forks) ?? 0
        openIssues = try box.decodeIfPresent(Int.self, forKey: .openIssues) ?? 0
        let license = try box.decodeIfPresent(License.self, forKey: .license)
        licenseName = license?.spdxId.flatMap { $0 == "NOASSERTION" ? nil : $0 } ?? license?.name
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encodeIfPresent(description, forKey: .description)
        try box.encode(stars, forKey: .stars)
        try box.encode(forks, forKey: .forks)
        try box.encode(openIssues, forKey: .openIssues)
    }

    public static func decode(_ data: Data) throws -> GitHubRepositoryInfo {
        try JSONDecoder().decode(GitHubRepositoryInfo.self, from: data)
    }
}

public enum RelativeTime {
    /// "5 minutes ago", "yesterday", or "just now" for the last few seconds. `nil` date: "never".
    public static func text(for date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        if abs(now.timeIntervalSince(date)) < 10 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = Locale(identifier: "en_US")
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// "1.2k" for counts of a thousand or more.
    public static func compactCount(_ count: Int) -> String {
        count < 1000 ? "\(count)" : String(format: "%.1fk", Double(count) / 1000).replacingOccurrences(of: ".0k", with: "k")
    }
}
