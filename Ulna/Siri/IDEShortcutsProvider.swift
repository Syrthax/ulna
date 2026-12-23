import AppIntents
import Foundation

/// Registers Ulna's built-in Siri phrases and App Shortcuts upon launch.
struct IDEShortcutsProvider: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .navy

    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: VibeCodeEditIntent(),
            phrases: [
                "Vibe code in \(.applicationName)",
                "Refactor code in \(.applicationName)",
                "Edit \(\.$targetFile) in \(.applicationName)",
                "Write code in \(.applicationName)",
            ],
            shortTitle: "Vibe Code",
            systemImageName: "sparkles"
        )

        AppShortcut(
            intent: FixActiveErrorsIntent(),
            phrases: [
                "Fix in \(.applicationName)",
                "Fix code in \(.applicationName)",
                "Fix errors in \(.applicationName)",
                "Fix active errors in \(.applicationName)",
                "Fix errors in \(\.$targetFile) with \(.applicationName)",
                "Fix \(\.$diagnostic) in \(.applicationName)",
            ],
            shortTitle: "Fix Active Errors",
            systemImageName: "wrench.and.screwdriver"
        )

        AppShortcut(
            intent: ExplainSelectionIntent(),
            phrases: [
                "Explain this code in \(.applicationName)",
                "Explain selection in \(.applicationName)",
                "Explain \(\.$targetFile) in \(.applicationName)",
            ],
            shortTitle: "Explain Code",
            systemImageName: "text.alignleft"
        )

        AppShortcut(
            intent: RunWorkspaceTaskIntent(),
            phrases: [
                "Run workspace task in \(.applicationName)",
                "Run code in \(.applicationName)",
                "Build and test in \(.applicationName)",
            ],
            shortTitle: "Run Workspace Task",
            systemImageName: "play.fill"
        )

        AppShortcut(
            intent: OpenCodeFileIntent(),
            phrases: [
                "Open \(\.$target) in \(.applicationName)",
            ],
            shortTitle: "Open Code File",
            systemImageName: "doc.text"
        )
    }
}
