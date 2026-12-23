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
        guard userActivity.activityType == EditorContextActivity.activityType,
              let path = userActivity.userInfo?["filePath"] as? String else {
            return false
        }
        return IDEBridge.shared.openFile(URL(fileURLWithPath: path)) != nil
    }
}
