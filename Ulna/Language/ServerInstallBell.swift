import SwiftUI

/// Toolbar bell shown while Ulna installs a language server (and after, until dismissed).
struct ServerInstallBell: View {
    @Bindable var installer: ServerInstaller
    @State private var show = false

    var body: some View {
        Button(title, systemImage: symbol) { show = true }
            .help(title)
            .accessibilityIdentifier("toolbar.serverBell")
            .popover(isPresented: $show, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        if case .installing = installer.activity {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Dismiss") { show = false; installer.dismiss() }
                        }
                    }
                }
                .padding(14)
                .frame(width: 320)
            }
    }

    private var symbol: String {
        switch installer.activity {
        case .failed: "exclamationmark.bell.fill"
        case .installed: "bell.badge.fill"
        default: "arrow.down.circle.fill"
        }
    }

    private var title: String {
        switch installer.activity {
        case .installing(let name, _)?: "Installing \(name) language server…"
        case .installed(let name)?: "\(name) language server is ready"
        case .failed(let name, _)?: "Couldn't install \(name) language server"
        case nil: ""
        }
    }

    private var detail: String {
        switch installer.activity {
        case .installing(_, let megabytes)?:
            "Downloading about \(megabytes) MB from npm and unpacking it. Expect some network use and a short CPU spike. "
                + "Ulna keeps working, and suggestions improve when it finishes. You can turn this off in Settings → Editor."
        case .installed?: "Code suggestions, errors and go-to-definition now use it."
        case .failed(_, let reason)?: "\(reason). Ulna keeps using basic suggestions; it won't retry until you relaunch."
        case nil: ""
        }
    }
}
