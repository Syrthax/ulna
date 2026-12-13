import Foundation
import UserNotifications

/// Posts a "new version" notification when the launch-time check finds an update. Marked time-sensitive so it breaks
/// through Focus modes (macOS honours that only for apps signed with the time-sensitive entitlement; without it the
/// notification is delivered as a normal one).
enum UpdateNotifier {
    @MainActor private static var announced: Set<String> = []

    @MainActor static func announce(version: String) {
        guard announced.insert(version).inserted else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Ulna \(version) is available"
            content.body = "Click the bell in Ulna's toolbar to see what's new and update."
            content.interruptionLevel = .timeSensitive
            let request = UNNotificationRequest(identifier: "ulna.update.\(version)", content: content, trigger: nil)
            center.add(request)
        }
    }
}
