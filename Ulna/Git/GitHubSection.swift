import SwiftUI
import UlnaCore

/// GitHub info for the `origin` remote: repo links, open pull requests, open issues.
struct GitHubSection: View {
    let git: GitModel
    @Binding var expanded: Set<String>

    var body: some View {
        if let repo = git.repo {
            Section {
                Button { git.openOnGitHub() } label: {
                    Label(repo.fullName, systemImage: "link").lineLimit(1)
                }
                .buttonStyle(.ulnaHover)
                .contextMenu {
                    Button("Open Repository") { git.openOnGitHub() }
                    Button("Open Pull Requests") { git.openOnGitHub("/pulls") }
                    Button("Open Issues") { git.openOnGitHub("/issues") }
                    Button("Open Actions") { git.openOnGitHub("/actions") }
                }
                .help("Open \(repo.fullName) on GitHub")
                switch git.github {
                case .idle, .loading:
                    HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
                case .unavailable(let message):
                    Text(message).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                case .loaded(let pulls, let issues):
                    DisclosureGroup(isExpanded: binding("pulls")) {
                        if pulls.isEmpty { empty("No open pull requests") }
                        ForEach(pulls) { pull in
                            row(
                                symbol: pull.isDraft ? "circle.dashed" : "arrow.triangle.pull",
                                title: pull.title, number: pull.number, detail: pull.author?.login,
                                highlight: pull.headRefName == git.status.branch, url: pull.url
                            )
                        }
                    } label: {
                        Label("Pull Requests · \(pulls.count)", systemImage: "arrow.triangle.pull")
                    }
                    DisclosureGroup(isExpanded: binding("issues")) {
                        if issues.isEmpty { empty("No open issues") }
                        ForEach(issues) { issue in
                            row(symbol: "smallcircle.filled.circle", title: issue.title, number: issue.number,
                                detail: nil, highlight: false, url: issue.url)
                        }
                    } label: {
                        Label("Issues · \(issues.count)", systemImage: "smallcircle.filled.circle")
                    }
                }
            } header: {
                Label("GitHub", systemImage: "globe")
            }
        }
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(key) },
            set: { if $0 { expanded.insert(key) } else { expanded.remove(key) } }
        )
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    private func row(symbol: String, title: String, number: Int, detail: String?, highlight: Bool, url: String) -> some View {
        Button { git.open(urlString: url) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(2)
                Text("#\(number)" + (detail.map { " · \($0)" } ?? "") + (highlight ? " · current branch" : ""))
                    .font(.caption).foregroundStyle(highlight ? Color.accentColor : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.ulnaHover)
        .help("Open #\(number) on GitHub")
    }
}
