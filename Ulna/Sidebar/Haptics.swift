import AppKit

/// Trackpad feedback for the explorer (no-op on hardware without a Force Touch trackpad).
@MainActor
enum Haptics {
    /// Something snapped into place: a drop target became active.
    static func align() { perform(.alignment) }
    /// A discrete action completed: dropped, renamed.
    static func confirm() { perform(.levelChange) }
    /// A gesture was recognised: rename started.
    static func tick() { perform(.generic) }

    private static func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
