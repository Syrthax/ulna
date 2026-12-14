import Foundation
import Testing
@testable import UlnaCore

@Suite("GitHub")
struct GitHubTests {
    @Test func parsesUserAndInitials() throws {
        let json = #"{"login":"octo-cat","name":"Octo Cat","avatar_url":"https://avatars.githubusercontent.com/u/1?v=4"}"#
        let user = try #require(GitHubCLI.parseUser(Data(json.utf8)))
        #expect(user.login == "octo-cat" && user.displayName == "Octo Cat" && user.initials == "OC")
        #expect(user.avatarURL?.host == "avatars.githubusercontent.com")
        let bare = try #require(GitHubCLI.parseUser(Data(#"{"login":"solo","name":null,"avatar_url":null}"#.utf8)))
        #expect(bare.displayName == "solo" && bare.initials == "S")
        #expect(GitHubCLI.parseUser(Data("not json".utf8)) == nil)
    }

    @Test func parsesRepositoryLines() {
        let text = """
        {"n":"me/app","d":"An app","p":true,"f":false,"t":"2026-12-01T10:00:00Z"}
        {"n":"org/lib","d":null,"p":false,"f":true,"t":null}
        garbage
        """
        let repos = GitHubCLI.parseRepositories(text)
        #expect(repos.map(\.fullName) == ["me/app", "org/lib"])
        #expect(repos[0].isPrivate && repos[0].pushedAt != nil && repos[0].name == "app" && repos[0].owner == "me")
        #expect(repos[1].isFork && repos[1].description == nil)
    }

    @Test func findsLocalClonesByRemote() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ulna-repos-\(UUID().uuidString)")
        func makeRepo(_ path: String, remote: String?) throws -> URL {
            let folder = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
            var config = "[core]\n\tbare = false\n"
            if let remote { config += "[remote \"origin\"]\n\turl = \(remote)\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n" }
            try config.write(to: folder.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
            return folder
        }
        let direct = try makeRepo("ulna", remote: "git@github.com:Syrthax/ulna.git")
        _ = try makeRepo("work/Tool", remote: "https://github.com/acme/tool.git")
        _ = try makeRepo("nogit", remote: nil)
        _ = try makeRepo("other", remote: "https://gitlab.com/x/y.git")
        let elsewhere = try makeRepo("far/away/deep", remote: "https://github.com/me/deep.git")
        let index = LocalRepositories.index(roots: [root], known: [elsewhere])
        #expect(index["syrthax/ulna"]?.lastPathComponent == direct.lastPathComponent)
        #expect(index["acme/tool"]?.lastPathComponent == "Tool")
        #expect(index["me/deep"] != nil, "known folders are included regardless of depth")
        #expect(index.count == 3)
    }
}

@Suite struct GitHubProfileTests {
    @Test func parsesProfile() throws {
        let json = #"{"login":"octo","name":"Octo Cat","avatar_url":"https://a/b.png","html_url":"https://github.com/octo","bio":"hi","company":null,"location":"SF","public_repos":7,"followers":3,"following":2,"created_at":"2020-01-02T03:04:05Z"}"#
        let profile = try #require(GitHubCLI.parseProfile(Data(json.utf8)))
        #expect(profile.displayName == "Octo Cat")
        #expect(profile.publicRepos == 7)
        #expect(profile.company == nil)
        #expect(profile.createdAt != nil)
    }

    @Test func parsesContributionCalendar() throws {
        let json = #"{"data":{"viewer":{"contributionsCollection":{"contributionCalendar":{"totalContributions":5,"weeks":[{"contributionDays":[{"date":"2026-01-04","contributionCount":0,"contributionLevel":"NONE"},{"date":"2026-01-05","contributionCount":5,"contributionLevel":"FOURTH_QUARTILE"}]}]}}}}}"#
        let calendar = try #require(GitHubCLI.parseContributions(Data(json.utf8)))
        #expect(calendar.total == 5)
        #expect(calendar.weeks.count == 1)
        #expect(calendar.weeks[0].map(\.level) == [0, 4])
    }
}
