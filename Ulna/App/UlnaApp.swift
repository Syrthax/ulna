import AppIntents
import AppKit
import SwiftUI
import UlnaCore

@main
struct UlnaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // Before any view reads a setting.
        Preferences.register()
    }

    var body: some Scene {
        // Declared first so a launch with nothing to restore shows only this, like Xcode's start window.
        Window("Welcome to Ulna", id: "startup") {
            StartupView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)

        WindowGroup(id: "workspace") {
            WorkspaceWindow()
        }
        .defaultSize(width: 1200, height: 780)
        .windowToolbarStyle(.unified)
        .commands { UlnaCommands() }

        Settings {
            SettingsView()
        }
    }
}

extension FocusedValues {
    @Entry var workspace: WorkspaceModel?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.app.info("Ulna launched")
        // An IDE should not get "Press and hold" accent popups while typing code.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        PreferencesObserver.shared.start()
        SettingsSyncService.shared.start()
        CrashReporter.shared.start()
        IDEShortcutsProvider.updateAppShortcutParameters()
        #if DEBUG
        DebugSnapshot.scheduleIfRequested()
        DebugSnapshot.scheduleScenarioIfRequested()
        DebugSnapshot.scheduleActionsIfRequested()
        #endif
    }

    /// Never lose work on quit: offer to save every unsaved file across all windows.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = WorkspaceRegistry.shared.all.filter(\.hasUnsavedChanges)
        guard !dirty.isEmpty else { return .terminateNow }
        let count = dirty.flatMap(\.documents).filter(\.isDirty).count

        let alert = NSAlert()
        alert.messageText = count == 1 ? "You have 1 unsaved file." : "You have \(count) unsaved files."
        alert.informativeText = "Do you want to save your changes before quitting?"
        alert.addButton(withTitle: "Save All")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don’t Save")
        alert.buttons.last?.hasDestructiveAction = true

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let saved = dirty.map { $0.saveAll() }
            return saved.contains(false) ? .terminateCancel : .terminateNow
        case .alertThirdButtonReturn:
            dirty.forEach { $0.discardUnsavedInSession = true }
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        WorkspaceRegistry.shared.all.forEach { $0.saveSessionNow() }
        CrashReporter.shared.markCleanExit()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        if let target = SpotlightIndex.target(of: userActivity) {
            switch target {
            case .folder(let url): open(folder: url, file: nil)
            case .file(let url):
                if IDEBridge.shared.openFile(url) == nil {
                    // No window has its project: open the project around it (git root, else its folder).
                    open(folder: Self.projectRoot(for: url), file: url)
                }
            }
            return true
        }
        guard userActivity.activityType == EditorContextActivity.activityType,
              let path = userActivity.userInfo?["filePath"] as? String else {
            return false
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let workspace = IDEBridge.shared.openFile(url) ?? {
            open(folder: Self.projectRoot(for: url), file: url)
            return nil
        }()
        // Handoff and Siri suggestions carry the caret: put it back.
        if let workspace, let line = userActivity.userInfo?["selectionStartLine"] as? Int {
            let character = userActivity.userInfo?["selectionStartCharacter"] as? Int ?? 0
            workspace.reveal(url, at: .init(line: line, character: character))
        }
        return true
    }

    private func open(folder: URL, file: URL?) {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        if let existing = WorkspaceRegistry.shared.all.first(where: { $0.rootURL?.standardizedFileURL == folder.standardizedFileURL }) {
            // Opening a file in it brings its window forward (the active document's window becomes key).
            if let file { existing.open(file) }
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let opener = StartupLauncher.opener else { return }
        StartupLauncher.open(.init(folder: folder, file: file), openWindow: opener)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The nearest enclosing folder with a `.git`, else the file's own folder.
    private static func projectRoot(for file: URL) -> URL {
        var folder = file.deletingLastPathComponent()
        while folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder }
            folder = folder.deletingLastPathComponent()
        }
        return file.deletingLastPathComponent()
    }
}
