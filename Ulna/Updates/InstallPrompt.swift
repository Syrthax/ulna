import AppKit

/// "Ulna X is ready": Install and Relaunch counts down from 30 seconds and then goes ahead, because someone who
/// has just downloaded an update expects it to be installed. Install Later leaves it to install on quit.
@MainActor
enum InstallPrompt {
    private static let seconds = 30
    private static var isShowing = false

    static func show(version: String, install: @escaping @MainActor () -> Void) {
        guard !isShowing else { return }
        isShowing = true

        let alert = NSAlert()
        alert.messageText = "Ulna \(version) is ready to install"
        alert.informativeText = "Ulna will quit and reopen to finish the update."
        alert.icon = NSApp.applicationIconImage
        let installButton = alert.addButton(withTitle: "Install and Relaunch (\(seconds))")
        alert.addButton(withTitle: "Install Later")

        let countdown = Task { @MainActor in
            for remaining in stride(from: seconds - 1, through: 0, by: -1) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if remaining == 0 {
                    if let parent = alert.window.sheetParent {
                        parent.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
                    } else {
                        NSApp.stopModal(withCode: .alertFirstButtonReturn)
                    }
                } else {
                    installButton.title = "Install and Relaunch (\(remaining))"
                }
            }
        }

        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { code in
            countdown.cancel()
            isShowing = false
            if code == .alertFirstButtonReturn { install() }
        }

        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window) { code in MainActor.assumeIsolated { finish(code) } }
        } else {
            finish(alert.runModal())
        }
    }
}
