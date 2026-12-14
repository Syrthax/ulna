import Foundation

/// The signed-in account's public details, from `gh api user`.
public struct GitHubProfile: Sendable, Equatable {
    public let login: String
    public let name: String?
    public let avatarURL: URL?
    public let profileURL: URL?
    public let bio: String?
    public let company: String?
    public let location: String?
    public let email: String?
    public let publicRepos: Int
    public let followers: Int
    public let following: Int
    public let createdAt: Date?

    public var displayName: String { (name?.isEmpty == false ? name : nil) ?? login }
}

/// One day of the contribution graph. `level` is 0 (none) … 4 (most), GitHub's own quartiles.
public struct ContributionDay: Sendable, Equatable {
    public let date: Date
    public let count: Int
    public let level: Int
}

public struct ContributionCalendar: Sendable, Equatable {
    public let total: Int
    /// Oldest week first; each week is Sunday…Saturday (the first and last may be partial).
    public let weeks: [[ContributionDay]]
}

extension GitHubCLI {
    public static func profile() async -> GitHubProfile? {
        guard let gh = await locate() else { return nil }
        let result = await ProcessRunner.run(gh, arguments: ["api", "user"], directory: nil, environment: await environment(), timeout: 20)
        guard let result, result.succeeded else { return nil }
        return parseProfile(Data(result.output.utf8))
    }

    /// The last year of contributions for the signed-in user.
    public static func contributions() async -> ContributionCalendar? {
        guard let gh = await locate() else { return nil }
        let query = "query { viewer { contributionsCollection { contributionCalendar { totalContributions weeks { contributionDays { date contributionCount contributionLevel } } } } } }"
        let result = await ProcessRunner.run(
            gh, arguments: ["api", "graphql", "-f", "query=\(query)"], directory: nil, environment: await environment(), timeout: 30
        )
        guard let result, result.succeeded else { return nil }
        return parseContributions(Data(result.output.utf8))
    }

    static func parseProfile(_ data: Data) -> GitHubProfile? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let login = object["login"] as? String else { return nil }
        func text(_ key: String) -> String? {
            guard let value = object[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return value
        }
        return GitHubProfile(
            login: login, name: text("name"), avatarURL: text("avatar_url").flatMap(URL.init(string:)),
            profileURL: text("html_url").flatMap(URL.init(string:)), bio: text("bio"), company: text("company"),
            location: text("location"), email: text("email"), publicRepos: object["public_repos"] as? Int ?? 0,
            followers: object["followers"] as? Int ?? 0, following: object["following"] as? Int ?? 0,
            createdAt: text("created_at").flatMap { ISO8601DateFormatter().date(from: $0) }
        )
    }

    static func parseContributions(_ data: Data) -> ContributionCalendar? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let calendar = ((((root["data"] as? [String: Any])?["viewer"] as? [String: Any])?["contributionsCollection"]
                  as? [String: Any])?["contributionCalendar"]) as? [String: Any],
              let rawWeeks = calendar["weeks"] as? [[String: Any]] else { return nil }
        var formatter = Date.ISO8601FormatStyle(timeZone: TimeZone(identifier: "UTC") ?? .gmt)
        formatter = formatter.year().month().day()
        let levels = ["NONE": 0, "FIRST_QUARTILE": 1, "SECOND_QUARTILE": 2, "THIRD_QUARTILE": 3, "FOURTH_QUARTILE": 4]
        let weeks: [[ContributionDay]] = rawWeeks.map { week in
            ((week["contributionDays"] as? [[String: Any]]) ?? []).compactMap { day in
                guard let text = day["date"] as? String, let date = try? Date(text, strategy: formatter) else { return nil }
                return ContributionDay(
                    date: date, count: day["contributionCount"] as? Int ?? 0,
                    level: levels[day["contributionLevel"] as? String ?? ""] ?? 0
                )
            }
        }
        return ContributionCalendar(total: calendar["totalContributions"] as? Int ?? 0, weeks: weeks.filter { !$0.isEmpty })
    }
}
