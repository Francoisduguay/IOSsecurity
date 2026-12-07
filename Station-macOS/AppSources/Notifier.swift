import Foundation
import UserNotifications
import QRRoundsCore

/// Shows the station's alerts as macOS notifications.
///
/// The text is generic on purpose (`StationAlert.title` and `notificationBody`): notifications can
/// show on the lock screen and stay in Notification Center, so they never carry names, positions or
/// codes. The details are only in the app. Core limits them to one per category a minute.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// Asks once for permission. If the supervisor refuses, the alerts still show in the app.
    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func post(_ alert: StationAlert) {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.notificationBody
        content.sound = .default
        let request = UNNotificationRequest(identifier: "alert-\(alert.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// Shows the notification even while the app is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
