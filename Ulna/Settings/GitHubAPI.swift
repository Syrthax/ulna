import Foundation
import Observation
import UlnaCore

/// A value that loads once per session: skeleton while loading, a failure state with Retry.
enum Loadable<Value: Sendable>: Sendable {
    case idle, loading, loaded(Value), failed

    var value: Value? {
        if case .loaded(let loaded) = self { loaded } else { nil }
    }
}

/// Reads two public, unauthenticated GitHub endpoints for the Settings pages. Nothing identifying is sent beyond a
/// generic User-Agent. Results are cached for the session; there is no polling.
@MainActor
@Observable
final class GitHubAPI {
    static let shared = GitHubAPI()

    private(set) var release = Loadable<GitHubReleaseInfo>.idle
    private(set) var repository = Loadable<GitHubRepositoryInfo>.idle

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    func loadRelease(force: Bool = false) async {
        if !force, case .loaded = release { return }
        if case .loading = release { return }
        release = .loading
        do {
            release = .loaded(try await Self.fetch(ProjectLinks.apiLatestRelease, GitHubReleaseInfo.decode))
        } catch {
            release = .failed
        }
    }

    func loadRepository(force: Bool = false) async {
        if !force, case .loaded = repository { return }
        if case .loading = repository { return }
        repository = .loading
        do {
            repository = .loaded(try await Self.fetch(ProjectLinks.apiRepository, GitHubRepositoryInfo.decode))
        } catch {
            repository = .failed
        }
    }

    private nonisolated static func fetch<T: Sendable>(_ url: URL, _ decode: @Sendable (Data) throws -> T) async throws -> T {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("Ulna", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data)
    }
}

enum AppInfo {
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?" }

    static var newIssueURL: URL? {
        ProjectLinks.newIssueURL(version: version, build: build, osVersion: ProcessInfo.processInfo.operatingSystemVersionString)
    }
}
