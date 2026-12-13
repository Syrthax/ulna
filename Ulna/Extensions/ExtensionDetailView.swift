import SwiftUI
import UlnaCore
import WebKit

/// An extension's page, like VS Code's: header with actions, then the README.
struct ExtensionDetailView: View {
    let item: MarketplaceExtension
    @Bindable var model: ExtensionsModel
    let onClose: () -> Void
    @State private var readme: String?
    @State private var loaded = false

    private var installed: InstalledExtension? { model.installed.first { $0.id == item.id } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let readme {
                ReadmeWebView(markdown: readme)
            } else if loaded {
                ContentUnavailableView("No README", systemImage: "doc.text", description: Text("This extension has no description page."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            // Search results carry no README link; the full record does.
            let full = item.files.readme == nil
                ? await OpenVSXClient.lookup(namespace: item.namespace, name: item.name) : item
            if let full { readme = await OpenVSXClient.readme(of: full) }
            loaded = true
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            AsyncImage(url: item.files.icon.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Image(systemName: "puzzlepiece.extension").font(.largeTitle).foregroundStyle(.secondary)
            }
            .frame(width: 72, height: 72)
            .clipShape(.rect(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.title.bold()).lineLimit(1)
                Text("\(item.namespace) · v\(item.version)").foregroundStyle(.secondary)
                if let text = item.description, !text.isEmpty { Text(text).lineLimit(2) }
                HStack(spacing: 12) {
                    if let count = item.downloadCount {
                        Label(count.formatted(.number.notation(.compactName)) + " downloads", systemImage: "arrow.down.circle")
                    }
                    if let rating = item.averageRating, rating > 0 {
                        Label(rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                HStack {
                    actionButton
                    Button("Open on Open VSX") { NSWorkspace.shared.open(OpenVSXClient.pageURL(for: item)) }.ulnaHoverLift()
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
            Button("Close", systemImage: "xmark", action: onClose)
                .labelStyle(.iconOnly).buttonStyle(.ulnaIcon(inset: 3)).help("Close")
        }
        .padding(20)
    }

    @ViewBuilder private var actionButton: some View {
        if let state = model.downloads[item.id] {
            DownloadRing(state: state, size: 28, toggle: { model.togglePause(item.id) }, cancel: { model.cancelDownload(item.id) })
        } else if let installed {
            if installed.version != item.version {
                Button("Update") { model.install(item) }.buttonStyle(.borderedProminent).ulnaHoverLift()
            }
            Button("Uninstall", role: .destructive) { model.uninstall(installed) }.ulnaHoverLift()
        } else {
            Button("Install") { model.install(item) }.buttonStyle(.borderedProminent).ulnaHoverLift()
        }
    }
}

private struct ReadmeWebView: NSViewRepresentable {
    let markdown: String

    func makeCoordinator() -> PreviewView.Coordinator { PreviewView.Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        guard context.coordinator.lastKey != markdown else { return }
        context.coordinator.lastKey = markdown
        let body = MarkdownRenderer.html(Self.withoutHTMLTags(markdown))
        view.loadHTMLString(PreviewView.page(body: "<article>\(body)</article>", bottomInset: 0, extraCSS: ""), baseURL: nil)
    }

    /// The renderer shows raw HTML as text, which READMEs full of `<img>` and `<sub>` make ugly: drop tags outside code fences.
    static func withoutHTMLTags(_ markdown: String) -> String {
        var inFence = false
        return markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); return String(line) }
            if inFence { return String(line) }
            return String(line).replacingOccurrences(of: "</?[a-zA-Z][^>]*>", with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }
}
