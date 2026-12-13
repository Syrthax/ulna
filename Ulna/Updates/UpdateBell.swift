import AppKit
import SwiftUI

/// Toolbar bell shown while an update is on offer. The popover lists the release notes.
struct UpdateBell: View {
    @Bindable var updater: UpdaterModel
    @State private var show = false

    var body: some View {
        Button("Update Available", systemImage: "bell.badge.fill") { show = true }
            .help("Ulna \(updater.pendingVersion ?? "") is available")
            .accessibilityIdentifier("toolbar.updateBell")
            .popover(isPresented: $show, arrowEdge: .bottom) { UpdateNotesView(updater: updater, close: { show = false }) }
    }
}

private struct UpdateNotesView: View {
    let updater: UpdaterModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ulna \(updater.pendingVersion ?? "") is available").font(.headline)
            ScrollView {
                Text(notes).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .frame(maxHeight: 220)
            HStack {
                Text(statusLine).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if updater.installNow != nil {
                    Button("Install and Relaunch") { close(); updater.relaunchNow() }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Install…") { close(); updater.checkForUpdates() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!updater.canCheck)
                }
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private var statusLine: String {
        switch updater.status {
        case .downloading: "Downloading…"
        case .readyToInstall: "Downloaded. Installs when Ulna quits"
        default: "Downloads automatically"
        }
    }

    private var notes: AttributedString {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]
        guard let html = updater.releaseNotes, let data = html.data(using: .utf8),
              let ns = try? NSMutableAttributedString(data: data, options: options, documentAttributes: nil)
        else { return AttributedString("No release notes for this version.") }
        ns.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: ns.length))
        ns.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: NSRange(location: 0, length: ns.length))
        return (try? AttributedString(ns, including: \.appKit)) ?? AttributedString(ns.string)
    }
}
