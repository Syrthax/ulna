#if DEBUG
import AppKit
import UlnaCore

/// Debug builds only: `-UlnaDebugSnapshot /path/prefix` writes `<prefix>.png` (the window drawn by AppKit
/// itself, so no Screen Recording permission is needed) and `<prefix>.txt` (editor view frames) after launch.
@MainActor
enum DebugSnapshot {
    static func scheduleIfRequested() {
        guard let prefix = UserDefaults.standard.string(forKey: "UlnaDebugSnapshot") else { return }
        let delay = UserDefaults.standard.double(forKey: "UlnaDebugSnapshotDelay")
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay > 0 ? delay : 4)) {
            capture(prefix: prefix)
        }
    }

    /// `-UlnaDebugFolder <dir> -UlnaDebugOpen <file> -UlnaDebugReplaceWith <file> -UlnaDebugReplaceAfter <s>`: opens the
    /// folder and file, then overwrites the file on disk, as an AI tool would. Drives the diff review without UI scripting.
    static func scheduleScenarioIfRequested() {
        let defaults = UserDefaults.standard
        guard let folder = defaults.string(forKey: "UlnaDebugFolder") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard let workspace = WorkspaceRegistry.shared.all.first else { return }
            workspace.openFolder(URL(fileURLWithPath: folder))
            if let file = defaults.string(forKey: "UlnaDebugOpen") { workspace.open(URL(fileURLWithPath: file)) }
        }
        if defaults.double(forKey: "UlnaDebugAcceptAfter") > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + defaults.double(forKey: "UlnaDebugAcceptAfter")) {
                WorkspaceRegistry.shared.all.first?.activeDocument?.editor.acceptReview()
            }
        }
        guard let file = defaults.string(forKey: "UlnaDebugOpen"), let source = defaults.string(forKey: "UlnaDebugReplaceWith") else { return }
        let after = max(defaults.double(forKey: "UlnaDebugReplaceAfter"), 6)
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            try? FileManager.default.removeItem(atPath: file)
            try? FileManager.default.copyItem(atPath: source, toPath: file)
        }
    }

    /// Debug builds: drive features without UI scripting (which can reach other running copies of Ulna).
    /// `-UlnaDebugBreakpoints 9,12` sets breakpoints in the active file, `-UlnaDebugStart YES` starts debugging,
    /// `-UlnaDebugSplitWith <file>` opens a file to the side, `-UlnaDebugScrollToLine <n>` scrolls, all after
    /// `-UlnaDebugActionsAfter <s>` seconds (default 6).
    static func scheduleActionsIfRequested() {
        let defaults = UserDefaults.standard
        let after = defaults.double(forKey: "UlnaDebugActionsAfter") > 0 ? defaults.double(forKey: "UlnaDebugActionsAfter") : 6
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            guard let workspace = WorkspaceRegistry.shared.all.first(where: { $0.rootURL != nil }) else { return }
            if let file = defaults.string(forKey: "UlnaDebugSplitWith"), let active = workspace.activeDocument {
                workspace.open(URL(fileURLWithPath: file))
                if let other = workspace.activeDocument, other.id != active.id {
                    workspace.activate(active)
                    workspace.openToSide(other)
                }
            }
            if let lines = defaults.string(forKey: "UlnaDebugBreakpoints"), let document = workspace.activeDocument {
                for line in lines.split(separator: ",").compactMap({ Int($0) }) {
                    workspace.debug.toggleBreakpoint(document.url, line: line - 1)
                }
            }
            if defaults.integer(forKey: "UlnaDebugScrollToLine") > 0 {
                workspace.activeDocument?.editor.goTo(line: defaults.integer(forKey: "UlnaDebugScrollToLine"))
            }
            if defaults.bool(forKey: "UlnaDebugStart") { workspace.startOrContinueDebugging() }
            // `-UlnaDebugInstallExtensions publisher.name,…` installs from Open VSX like the Install button.
            for id in (defaults.string(forKey: "UlnaDebugInstallExtensions") ?? "").split(separator: ",") {
                let parts = id.split(separator: ".", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                Task {
                    if let item = await OpenVSXClient.lookup(namespace: parts[0], name: parts[1]) {
                        ExtensionsModel.shared.install(item)
                    }
                }
            }
            if let command = defaults.string(forKey: "UlnaDebugRunCommand") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { PaletteCommands.run(command, in: workspace) }
            }
        }
    }

    /// `CGWindowListCreateImage` is unavailable to Swift in new SDKs but still exported; debug use only.
    private static func windowImage(_ number: Int) -> CGImage? {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let handle = dlopen(nil, RTLD_NOW), let symbol = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        let create = unsafeBitCast(symbol, to: Create.self)
        // optionIncludingWindow = 8; imageBoundsIgnoreFraming = 1 | bestResolution = 8
        return create(.null, 8, UInt32(number), 1 | 8)?.takeRetainedValue()
    }

    static func capture(prefix: String) {
        let candidates = NSApp.windows.filter { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) }
        // Prefer a workspace window over the Welcome window, which can still be open behind it.
        let workspace = candidates.first { !($0.identifier?.rawValue.contains("startup") ?? false) && $0.title != "Welcome to Ulna" }
        guard let window = workspace ?? candidates.first,
              let frameView = window.contentView?.superview else { return }
        // Window-server image of our own window (includes glass and layer-backed text); no permission needed.
        if let image = windowImage(window.windowNumber) {
            let rep = NSBitmapImageRep(cgImage: image)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: prefix + ".png"))
        } else if let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) {
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: prefix + ".png"))
        }
        // Popups (suggestions, etc.) and sheets are separate windows: save each one too.
        let extras = NSApp.windows.filter { $0.isVisible && $0 !== window && $0.frame.width > 40 }
        for (number, panel) in extras.enumerated() {
            if let image = windowImage(panel.windowNumber) {
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: prefix + "-panel\(number).png"))
            }
        }
        var lines: [String] = ["window \(window.frame)"]
        func walk(_ view: NSView, depth: Int) {
            let name = String(describing: type(of: view))
            let interesting = ["Editor", "Completion", "Glass", "Hosting", "Review", "Overlay"].contains { name.contains($0) }
            if view is NSScrollView || view is NSTextView || view is NSRulerView || interesting {
                var line = String(repeating: "  ", count: depth) + "\(name) frame=\(view.frame) hidden=\(view.isHidden)"
                if let textView = view as? NSTextView {
                    line += " len=\(textView.string.count) container=\(textView.textContainer?.size ?? .zero)"
                    line += " origin=\(textView.textContainerOrigin) inset=\(textView.textContainerInset)"
                    let clip = textView.enclosingScrollView?.contentView
                    line += " clip=\(clip?.bounds ?? .zero) clipFrame=\(clip?.frame ?? .zero)"
                    if let layout = textView.textLayoutManager {
                        var frames: [String] = []
                        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: []) { fragment in
                            frames.append("\(fragment.layoutFragmentFrame)")
                            return frames.count < 3
                        }
                        line += " fragments=\(frames)"
                    }
                    line += " visible=\(textView.visibleRect) textColor=\(String(describing: textView.textColor))"
                }
                lines.append(line)
            }
            for subview in view.subviews { walk(subview, depth: depth + 1) }
        }
        walk(frameView, depth: 0)
        try? lines.joined(separator: "\n").write(toFile: prefix + ".txt", atomically: true, encoding: .utf8)
    }
}
#endif
