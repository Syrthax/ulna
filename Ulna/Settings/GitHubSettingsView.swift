import AppKit
import SwiftUI
import UlnaCore

/// The "GitHub" tab: repository card with live stats and links to the project.
struct GitHubSettingsView: View {
    private let api = GitHubAPI.shared
    private let account = GitHubAccountModel.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                GitHubAccountCard(account: account)
                repositoryCard
                SettingsCard(title: "Links") {
                    VStack(spacing: 0) {
                        LinkRow(title: "Repository", systemImage: "folder", url: ProjectLinks.repository)
                        LinkRow(title: "Releases", systemImage: "shippingbox", url: ProjectLinks.releases)
                        LinkRow(title: "Issues", systemImage: "exclamationmark.circle", url: ProjectLinks.issues)
                        LinkRow(title: "New issue", subtitle: "Prefilled with your Ulna and macOS versions",
                                systemImage: "square.and.pencil", url: AppInfo.newIssueURL)
                        LinkRow(title: "Pull requests", systemImage: "arrow.triangle.pull", url: ProjectLinks.pullRequests)
                        LinkRow(title: "Star on GitHub", systemImage: "star", url: ProjectLinks.repository)
                    }
                }
                SettingsCard(title: "Open source") {
                    Text("Ulna is free and open source under the MIT license. Contributions, bug reports and ideas are welcome.")
                        .font(.callout).foregroundStyle(.secondary)
                    VStack(spacing: 0) {
                        LinkRow(title: "Read the License", systemImage: "doc.text", url: ProjectLinks.license)
                        LinkRow(title: "Third-party notices", systemImage: "list.bullet.rectangle", url: ProjectLinks.thirdPartyNotices)
                        LinkRow(title: "Report a Problem…", systemImage: "ladybug", url: AppInfo.newIssueURL)
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.never)
        .frame(height: 580)
        .task { await api.loadRepository() }
        .task { await account.loadDetails() }
    }

    private var repositoryCard: some View {
        SettingsCard {
            HStack(spacing: 10) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ProjectLinks.slug).font(.headline)
                    Text("Public repository").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open") { NSWorkspace.shared.open(ProjectLinks.repository) }
                    .buttonStyle(.borderedProminent).ulnaHoverLift()
            }
            Group {
                switch api.repository {
                case .idle, .loading:
                    Skeleton(lines: 3)
                case .failed:
                    HStack {
                        Label("Couldn't reach GitHub.", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
                        Spacer()
                        Button("Retry") { Task { await api.loadRepository(force: true) } }
                            .buttonStyle(.bordered).ulnaHoverLift()
                    }
                case .loaded(let repo):
                    VStack(alignment: .leading, spacing: 10) {
                        Text(repo.description ?? "A code editor for macOS.").font(.callout)
                        HStack(spacing: 10) {
                            Stat(value: repo.stars, label: "Stars", systemImage: "star")
                            Stat(value: repo.forks, label: "Forks", systemImage: "tuningfork")
                            Stat(value: repo.openIssues, label: "Open issues", systemImage: "exclamationmark.circle")
                            Spacer()
                            Label(repo.licenseName ?? "MIT", systemImage: "scroll")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? nil : .snappy, value: api.repository.value?.stars)
        }
    }
}

private struct Stat: View {
    let value: Int
    let label: String
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(label, systemImage: systemImage).font(.caption).foregroundStyle(.secondary)
            Text(RelativeTime.compactCount(value))
                .font(.title3.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}
