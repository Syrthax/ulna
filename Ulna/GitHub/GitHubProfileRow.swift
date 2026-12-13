import SwiftUI
import UlnaCore

/// Account button at the bottom of the sidebar, like the one in Apple Music: avatar and name, with a menu.
struct GitHubProfileRow: View {
    let workspace: WorkspaceModel
    let account: GitHubAccountModel

    @State private var showMenu = false

    var body: some View {
        Button {
            showMenu = true
        } label: {
            HStack(spacing: 10) {
                avatar
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(account.user == nil ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.ulnaIcon(inset: 6, cornerRadius: 8))
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .popover(isPresented: $showMenu, arrowEdge: .top) { menu }
        .help(account.user.map { "Signed in to GitHub as \($0.login)" } ?? "Sign in to GitHub")
        .accessibilityIdentifier("sidebar.github")
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let user = account.user {
                item("View on GitHub", "safari") {
                    if let url = URL(string: "https://github.com/\(user.login)") { NSWorkspace.shared.open(url) }
                }
                item("Open from GitHub…", "arrow.down.circle") { workspace.showRepositories = true }
                Divider().padding(.vertical, 3)
                item("Sign Out of GitHub…", "rectangle.portrait.and.arrow.right") { confirmSignOut() }
            } else {
                item("Sign In to GitHub…", "person.crop.circle.badge.checkmark") { account.presentSignIn() }
            }
        }
        .padding(8)
        .frame(width: 230)
    }

    private func item(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            showMenu = false
            DispatchQueue.main.async(execute: action)
        } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .contentShape(.rect)
        }
        .buttonStyle(.ulnaHover)
    }

    private var title: String {
        if let user = account.user { return user.displayName }
        return account.state == nil ? "GitHub" : "Sign in to GitHub"
    }

    @ViewBuilder private var avatar: some View {
        if let user = account.user {
            AsyncImage(url: user.avatarURL.map { sized($0) }) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill).frame(width: 30, height: 30).clipShape(.circle)
                } else {
                    initials(user.initials)
                }
            }
            .frame(width: 30, height: 30)
        } else {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
        }
    }

    private func initials(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(LinearGradient(colors: [.mint, .orange], startPoint: .top, endPoint: .bottom), in: .circle)
    }

    private func sized(_ url: URL) -> URL {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let existing = parts?.queryItems ?? []
        parts?.queryItems = existing + [URLQueryItem(name: "s", value: "96")]
        return parts?.url ?? url
    }

    private func confirmSignOut() {
        let alert = NSAlert()
        alert.messageText = "Sign out of GitHub?"
        alert.informativeText = "Ulna uses the GitHub CLI’s login, so this signs `gh` out in your terminal too."
        alert.addButton(withTitle: "Sign Out")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { account.signOut() }
    }
}
