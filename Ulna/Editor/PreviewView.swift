import AppKit
import SwiftUI
import UlnaCore
import WebKit

/// How a previewable file (Markdown, SVG) is shown in the editor area.
enum DocumentViewMode: String, CaseIterable, Identifiable {
    case code = "Code"
    case preview = "Preview"
    var id: String { rawValue }
}

extension EditorDocument {
    /// Markdown and SVG can be rendered instead of edited as text.
    var isPreviewable: Bool { language.rawValue == "markdown" || language.rawValue == "svg" }
}

/// Renders the document's current text (including unsaved edits) in a script-free web view.
struct PreviewView: NSViewRepresentable {
    let document: EditorDocument
    var bottomInset: CGFloat = 0

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        // Reading `version` makes SwiftUI re-run this on every edit.
        _ = document.version
        let text = document.text
        let key = "\(document.id)-\(text.hashValue)-\(bottomInset)"
        guard context.coordinator.lastKey != key else { return }
        context.coordinator.lastKey = key
        let baseDirectory = document.url.deletingLastPathComponent()
        let page: String
        if document.language.rawValue == "svg" {
            page = Self.page(body: "<div class=\"svg\">\(text)</div>", bottomInset: bottomInset, extraCSS: Self.svgCSS)
        } else {
            let body = MarkdownRenderer.html(text) { Self.inlineImage($0, relativeTo: baseDirectory) }
            page = Self.page(body: "<article>\(body)</article>", bottomInset: bottomInset, extraCSS: "")
        }
        view.loadHTMLString(page, baseURL: baseDirectory)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastKey = ""

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
            if url.fragment != nil, url.scheme == nil || url.scheme == "about" { return .allow }
            if let scheme = url.scheme, ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
            return .cancel
        }
    }

    /// Local images become data URIs (a web view can't read arbitrary files from `loadHTMLString`).
    private static func inlineImage(_ path: String, relativeTo base: URL) -> String {
        if path.contains("://") || path.hasPrefix("data:") { return path }
        let decoded = path.removingPercentEncoding ?? path
        let url = decoded.hasPrefix("/") ? URL(fileURLWithPath: decoded) : base.appendingPathComponent(decoded)
        guard let data = try? Data(contentsOf: url), data.count < 8_000_000 else { return path }
        let mime: String
        switch url.pathExtension.lowercased() {
        case "svg": mime = "image/svg+xml"
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "gif": mime = "image/gif"
        case "webp": mime = "image/webp"
        default: return path
        }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    private static let svgCSS = """
    body { display: flex; align-items: center; justify-content: center; min-height: 100vh; margin: 0; padding: 24px; box-sizing: border-box; }
    .svg { max-width: 100%; max-height: 100%; }
    .svg svg { max-width: 100%; height: auto; }
    """

    static func page(body: String, bottomInset: CGFloat, extraCSS: String) -> String {
        """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: https:; style-src 'unsafe-inline'">
        <style>
        :root { color-scheme: light dark; }
        body { font: 15px/1.6 -apple-system, BlinkMacSystemFont, sans-serif; margin: 0; padding: 0 0 \(Int(bottomInset)) 0; }
        article { max-width: 820px; margin: 0 auto; padding: 24px 32px 48px; }
        h1, h2 { border-bottom: 1px solid rgba(128,128,128,.3); padding-bottom: .3em; }
        h1, h2, h3, h4 { margin: 1.4em 0 .6em; line-height: 1.25; }
        a { color: #0a84ff; text-decoration: none; } a:hover { text-decoration: underline; }
        code { font: 13px ui-monospace, Menlo, monospace; background: rgba(128,128,128,.18); padding: .15em .35em; border-radius: 5px; }
        pre { background: rgba(128,128,128,.14); padding: 12px 14px; border-radius: 8px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { margin: 1em 0; padding: 0 1em; border-left: 4px solid rgba(128,128,128,.4); color: gray; }
        table { border-collapse: collapse; margin: 1em 0; } th, td { border: 1px solid rgba(128,128,128,.35); padding: 6px 12px; }
        th { background: rgba(128,128,128,.12); } img { max-width: 100%; } hr { border: 0; border-top: 1px solid rgba(128,128,128,.35); }
        li.task { list-style: none; margin-left: -1.2em; }
        \(extraCSS)
        </style></head><body>\(body)</body></html>
        """
    }
}
