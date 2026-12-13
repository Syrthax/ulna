import AppKit
import SwiftUI
import UlnaCore

struct GitHubSignInSheet: View {
    let account: GitHubAccountModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "person.crop.circle.badge.checkmark")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.tint)
            switch account.state {
            case .noCLI:
                installCLI
            default:
                signIn
            }
        }
        .padding(28)
        .frame(width: 420)
    }

    @ViewBuilder private var signIn: some View {
        switch account.phase {
        case .idle, .starting:
            Text("Sign in to GitHub").font(.title2.weight(.semibold))
            Text("Open any of your repositories straight from GitHub, and see pull requests and issues for your projects. Ulna uses your GitHub CLI login and never stores a password or token.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not Now") { account.dismissSignIn() }
                    .keyboardShortcut(.cancelAction)
                    .ulnaHoverLift()
                Button {
                    account.startSignIn()
                } label: {
                    if account.phase == .starting { ProgressView().controlSize(.small) } else { Text("Sign In with GitHub") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(account.phase == .starting)
                .ulnaHoverLift()
            }
            Text("You can sign in later from the profile button at the bottom of the sidebar.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .waiting(let code):
            Text("Enter this code on GitHub").font(.title2.weight(.semibold))
            Text(code)
                .font(.system(size: 34, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            Text("The code is copied and github.com/login/device is open in your browser. Paste it there and approve.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { account.dismissSignIn() }.keyboardShortcut(.cancelAction).ulnaHoverLift()
                Button("Copy Code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
                .ulnaHoverLift()
                Button("Open github.com/login/device") {
                    if let url = URL(string: "https://github.com/login/device") { NSWorkspace.shared.open(url) }
                }
                .ulnaHoverLift()
            }
            ProgressView("Waiting for approval…").controlSize(.small)
        case .failed(let message):
            Text("Couldn’t sign in").font(.title2.weight(.semibold))
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(6)
            HStack {
                Button("Close") { account.dismissSignIn() }.keyboardShortcut(.cancelAction).ulnaHoverLift()
                Button("Try Again") { account.startSignIn() }.buttonStyle(.borderedProminent).ulnaHoverLift()
            }
        }
    }

    @ViewBuilder private var installCLI: some View {
        Text("GitHub CLI needed").font(.title2.weight(.semibold))
        Text("Ulna signs in through the GitHub CLI (`gh`). Install it once with Homebrew, then check again:")
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
        Text("brew install gh")
            .font(.system(.body, design: .monospaced))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.quaternary, in: .rect(cornerRadius: 8))
            .textSelection(.enabled)
        HStack {
            Button("Not Now") { account.dismissSignIn() }.keyboardShortcut(.cancelAction).ulnaHoverLift()
            Button("Copy Command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("brew install gh", forType: .string)
            }
            .ulnaHoverLift()
            Button("Check Again") { Task { await account.refresh() } }.buttonStyle(.borderedProminent).ulnaHoverLift()
        }
    }
}
