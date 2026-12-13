import Foundation
import Testing
@testable import UlnaCore

@Suite("ProjectInfo")
struct ProjectInfoTests {
    @Test func decodesRelease() throws {
        let json = #"{"tag_name":"v1.0.1","name":"Ulna 1.0.1","body":"Fixes\n- one","published_at":"2026-12-01T10:00:00Z","html_url":"https://github.com/Syrthax/ulna/releases/tag/v1.0.1","id":1}"#
        let release = try GitHubReleaseInfo.decode(Data(json.utf8))
        #expect(release.tagName == "v1.0.1" && release.name == "Ulna 1.0.1")
        #expect(release.body?.contains("Fixes") == true && release.publishedAt != nil)
        #expect(release.htmlURL?.lastPathComponent == "v1.0.1")
        let bare = try GitHubReleaseInfo.decode(Data(#"{"tag_name":"v2","body":null}"#.utf8))
        #expect(bare.body == nil && bare.publishedAt == nil)
        #expect(throws: (any Error).self) { try GitHubReleaseInfo.decode(Data("{}".utf8)) }
    }

    @Test func decodesRepository() throws {
        let json = #"{"description":"A code editor","stargazers_count":1234,"forks_count":5,"open_issues_count":7,"license":{"spdx_id":"MIT","name":"MIT License"}}"#
        let repo = try GitHubRepositoryInfo.decode(Data(json.utf8))
        #expect(repo.stars == 1234 && repo.forks == 5 && repo.openIssues == 7 && repo.licenseName == "MIT")
        let none = try GitHubRepositoryInfo.decode(Data(#"{"license":null}"#.utf8))
        #expect(none.stars == 0 && none.licenseName == nil)
    }

    @Test func buildsIssueURL() throws {
        let url = try #require(ProjectLinks.newIssueURL(version: "1.0.1", build: "3", osVersion: "Version 26.0"))
        #expect(url.host == "github.com" && url.path == "/Syrthax/ulna/issues/new")
        let body = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "body" }?.value
        #expect(body?.contains("**Ulna** 1.0.1 (3)") == true && body?.contains("**macOS** Version 26.0") == true)
    }

    @Test func relativeText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(RelativeTime.text(for: nil, now: now) == "never")
        #expect(RelativeTime.text(for: now.addingTimeInterval(-3), now: now) == "just now")
        #expect(RelativeTime.text(for: now.addingTimeInterval(-300), now: now) == "5 minutes ago")
        #expect(RelativeTime.compactCount(999) == "999" && RelativeTime.compactCount(1200) == "1.2k" && RelativeTime.compactCount(2000) == "2k")
    }
}
