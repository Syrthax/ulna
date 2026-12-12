import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UlnaLSP
import WebKit

/// One extension webview (an editor panel or a sidebar view): a `WKWebView` with a `vscode`-style bridge.
///
/// Extensions load their own files through `ulna-resource://local/<absolute path>`; only paths under the
/// roots the extension declared (`localResourceRoots`) are served.
@MainActor
@Observable
final class WebviewController: NSObject, Identifiable {
    nonisolated static let scheme = "ulna-resource"

    let id: String
    let viewType: String
    let isPanel: Bool
    var title: String
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored var onMessage: ((JSONValue) -> Void)?
    @ObservationIgnored var onCommand: ((String, [JSONValue]) -> Void)?
    @ObservationIgnored var onConsole: ((String) -> Void)?
    @ObservationIgnored private let resources: ResourceHandler
    @ObservationIgnored private var scriptsEnabled: Bool
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var pending: [String] = []

    init(id: String, viewType: String, isPanel: Bool, title: String, scriptsEnabled enableScripts: Bool, roots: [URL]) {
        self.id = id
        self.viewType = viewType
        self.isPanel = isPanel
        self.title = title
        resources = ResourceHandler(roots: roots)
        scriptsEnabled = enableScripts
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(resources, forURLScheme: Self.scheme)
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        controller.add(WeakMessageHandler(self), name: "ulna")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isInspectable = true
        webView.setValue(false, forKey: "drawsBackground")
    }

    /// The extension changed `webview.options` after creation.
    func update(scriptsEnabled: Bool, roots: [URL]) {
        self.scriptsEnabled = scriptsEnabled
        resources.setRoots(roots)
    }

    func setHTML(_ html: String) {
        loaded = false
        webView.loadHTMLString(html, baseURL: URL(string: "\(Self.scheme)://local/"))
    }

    func post(_ message: JSONValue) {
        guard let data = try? JSONEncoder().encode(message), var json = String(data: data, encoding: .utf8) else { return }
        json = json.replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        let script = "window.__ulnaReceive && window.__ulnaReceive(\(json));"
        if loaded {
            webView.evaluateJavaScript(script, completionHandler: nil)
        } else {
            pending.append(script)
        }
    }

    func teardown() {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "ulna")
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }

    // MARK: - Bridge script

    private static let bridgeScript = """
    (function () {
      var state;
      var acquired = false;
      var api = {
        postMessage: function (m) { window.webkit.messageHandlers.ulna.postMessage({ type: 'message', data: m === undefined ? null : m }); },
        getState: function () { return state; },
        setState: function (s) { state = s; return s; }
      };
      window.acquireVsCodeApi = function () {
        if (acquired) { throw new Error('An instance of the VS Code API has already been acquired'); }
        acquired = true; return api;
      };
      ['log', 'info', 'warn', 'error'].forEach(function (level) {
        var original = console[level];
        console[level] = function () {
          try {
            var text = Array.prototype.map.call(arguments, function (a) { return typeof a === 'string' ? a : (a && a.stack) || JSON.stringify(a); }).join(' ');
            window.webkit.messageHandlers.ulna.postMessage({ type: 'console', level: level, text: text });
          } catch (e) {}
          return original.apply(console, arguments);
        };
      });
      window.addEventListener('error', function (e) { console.error('Uncaught: ' + e.message + ' @ ' + e.filename + ':' + e.lineno); });
      window.addEventListener('unhandledrejection', function (e) { console.error('Unhandled rejection: ' + (e.reason && (e.reason.stack || e.reason.message) || e.reason)); });
      window.__ulnaReceive = function (m) { window.dispatchEvent(new MessageEvent('message', { data: m })); };
      var dark = ':root{--vscode-font-family:-apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;--vscode-font-size:13px;--vscode-font-weight:normal;'
        + '--vscode-editor-font-family:Menlo,Monaco,monospace;--vscode-editor-font-size:12px;--vscode-editor-background:#1e1e1e;--vscode-editor-foreground:#d4d4d4;'
        + '--vscode-foreground:#cccccc;--vscode-descriptionForeground:#9d9d9d;--vscode-disabledForeground:#6b6b6b;--vscode-errorForeground:#f48771;'
        + '--vscode-focusBorder:#0a84ff;--vscode-widget-border:#454545;--vscode-panel-border:#3c3c3c;--vscode-sideBar-background:#252526;--vscode-sideBar-foreground:#cccccc;'
                + '--vscode-button-background:#0a84ff;--vscode-button-foreground:#ffffff;--vscode-button-hoverBackground:#2b95ff;'
        + '--vscode-button-secondaryBackground:#3a3a3c;--vscode-button-secondaryForeground:#ffffff;'
        + '--vscode-input-background:#3c3c3c;--vscode-input-foreground:#cccccc;--vscode-input-border:#4a4a4a;--vscode-input-placeholderForeground:#8a8a8a;'
        + '--vscode-textLink-foreground:#4daafc;--vscode-textLink-activeForeground:#7cc0fd;--vscode-textCodeBlock-background:#2a2a2a;--vscode-textBlockQuote-background:#2a2a2a;'
                + '--vscode-list-hoverBackground:#2a2d2e;--vscode-list-activeSelectionBackground:#094771;'
        + '--vscode-list-activeSelectionForeground:#ffffff;--vscode-badge-background:#4d4d4d;--vscode-badge-foreground:#ffffff;'
        + '--vscode-dropdown-background:#3c3c3c;--vscode-dropdown-foreground:#f0f0f0;--vscode-dropdown-border:#4a4a4a;--vscode-scrollbarSlider-background:rgba(121,121,121,.4);'
        + '--vscode-editorWidget-background:#252526;--vscode-editorWidget-border:#454545;--vscode-toolbar-hoverBackground:rgba(90,93,94,.31);}';
            var light = '@media (prefers-color-scheme: light){:root{--vscode-editor-background:#ffffff;--vscode-editor-foreground:#1d1d1f;'
        + '--vscode-foreground:#3b3b3b;--vscode-descriptionForeground:#6e6e73;'
                + '--vscode-widget-border:#d0d0d0;--vscode-panel-border:#e0e0e0;--vscode-sideBar-background:#f3f3f3;--vscode-sideBar-foreground:#3b3b3b;'
        + '--vscode-input-background:#ffffff;--vscode-input-foreground:#1d1d1f;'
                + '--vscode-input-border:#c8c8c8;--vscode-textCodeBlock-background:#f0f0f0;--vscode-textBlockQuote-background:#f0f0f0;'
        + '--vscode-list-hoverBackground:#e8e8e8;--vscode-list-activeSelectionBackground:#d6ebff;'
                + '--vscode-list-activeSelectionForeground:#000000;--vscode-dropdown-background:#ffffff;--vscode-dropdown-foreground:#1d1d1f;'
        + '--vscode-button-secondaryBackground:#e4e4e6;--vscode-button-secondaryForeground:#1d1d1f;'
        + '--vscode-editorWidget-background:#f3f3f3;--vscode-badge-background:#c4c4c4;--vscode-badge-foreground:#333333;}}';
      var style = document.createElement('style');
      style.id = '_defaultStyles';
      style.textContent = dark + light + 'html{scrollbar-color:auto}body{margin:0;font-family:var(--vscode-font-family);font-size:var(--vscode-font-size);color:var(--vscode-foreground);}';
      document.documentElement.appendChild(style);
      function theme() {
        var isDark = !window.matchMedia('(prefers-color-scheme: light)').matches;
        var cls = isDark ? 'vscode-dark' : 'vscode-light';
        document.documentElement.setAttribute('data-vscode-theme-kind', cls);
        if (document.body) { document.body.classList.remove('vscode-dark', 'vscode-light'); document.body.classList.add(cls); }
      }
      document.addEventListener('DOMContentLoaded', theme);
      window.matchMedia('(prefers-color-scheme: light)').addEventListener('change', theme);
      document.addEventListener('click', function (e) {
        var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        if (!a) { return; }
        var href = a.getAttribute('href') || '';
        if (href.indexOf('command:') === 0 || /^https?:|^mailto:/.test(href)) {
          e.preventDefault();
          window.webkit.messageHandlers.ulna.postMessage({ type: 'link', href: href });
        }
      }, true);
    })();
    """

    // MARK: - Resource serving

    private final class ResourceHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URL]
        init(roots: [URL]) { stored = Self.normalize(roots) }
        private static func normalize(_ roots: [URL]) -> [URL] { roots.map { $0.resolvingSymlinksInPath().standardizedFileURL } }
        func setRoots(_ roots: [URL]) { lock.withLock { stored = Self.normalize(roots) } }
        var roots: [URL] { lock.withLock { stored } }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
            let file = URL(fileURLWithPath: url.path.removingPercentEncoding ?? url.path).resolvingSymlinksInPath().standardizedFileURL
            let allowed = roots.contains { file.path == $0.path || file.path.hasPrefix($0.path + "/") }
            guard allowed, let data = try? Data(contentsOf: file) else {
                task.didReceive(HTTPURLResponse(url: url, statusCode: allowed ? 404 : 403, httpVersion: nil, headerFields: nil) ?? URLResponse())
                task.didFinish()
                return
            }
            let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let headers = ["Content-Type": mime, "Content-Length": String(data.count), "Access-Control-Allow-Origin": "*", "Cache-Control": "no-cache"]
            task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) ?? URLResponse())
            task.didReceive(data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: WebviewController?
        init(_ target: WebviewController) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { target?.receive(message.body) }
        }
    }

    private func receive(_ body: Any) {
        guard let object = body as? [String: Any], let type = object["type"] as? String else { return }
        switch type {
        case "message":
            let payload = object["data"] ?? NSNull()
            guard JSONSerialization.isValidJSONObject([payload]),
                  let data = try? JSONSerialization.data(withJSONObject: [payload]),
                  let decoded = try? JSONDecoder().decode([JSONValue].self, from: data), let value = decoded.first else { return }
            onMessage?(value)
        case "console":
            onConsole?("\(object["level"] as? String ?? "log"): \(object["text"] as? String ?? "")")
        case "link":
            guard let href = object["href"] as? String else { return }
            open(link: href)
        default:
            break
        }
    }

    private func open(link href: String) {
        if href.hasPrefix("command:") {
            let rest = String(href.dropFirst("command:".count))
            let parts = rest.split(separator: "?", maxSplits: 1).map(String.init)
            var arguments: [JSONValue] = []
            if parts.count > 1, let decoded = parts[1].removingPercentEncoding, let data = decoded.data(using: .utf8),
               let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
                arguments = value.array ?? [value]
            }
            onCommand?(parts[0], arguments)
        } else if let url = URL(string: href), ["http", "https", "mailto"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension WebviewController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation?) {
        loaded = true
        for script in pending { webView.evaluateJavaScript(script, completionHandler: nil) }
        pending.removeAll()
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.allowsContentJavaScript = scriptsEnabled
        if action.navigationType == .linkActivated, let url = action.request.url {
            if url.scheme != Self.scheme { open(link: url.absoluteString) }
            decisionHandler(.cancel, preferences)
        } else {
            decisionHandler(.allow, preferences)
        }
    }

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = action.request.url { open(link: url.absoluteString) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// Hosts a controller's web view in SwiftUI.
struct WebviewHostView: NSViewRepresentable {
    let controller: WebviewController
    func makeNSView(context: Context) -> WKWebView { controller.webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
