import Foundation
import UserNotifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    private override init() {
        super.init()
        // GOTCHA: delegate must be set before any notification arrives, else
        // LSUIElement's "active-enough" state silently suppresses the banner.
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error = error {
                NSLog("Bettery: notification auth error: \(error)")
            }
            NSLog("Bettery: notification auth granted=\(granted)")
        }
    }

    // Used to surface an in-app banner when the OS has Bettery blocked —
    // otherwise notifyToggle/notifyFluctuation fail silently. Completes on main.
    func checkAuthorizationStatus(completion: @escaping (UNAuthorizationStatus) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async {
                completion(settings.authorizationStatus)
            }
        }
    }

    func notifyToggle(saverOn: Bool) {
        let content = UNMutableNotificationContent()
        content.title = "Bettery Toggled Low-Power Mode"
        content.body = saverOn ? "Currently On" : "Currently Off"
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                NSLog("Bettery: notification add failed: \(error)")
            }
        }
    }

    func notifyFluctuation() {
        let content = UNMutableNotificationContent()
        content.title = "CPU/GPU usage fluctuating."
        content.body = "Bettery may be less effective."
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                NSLog("Bettery: fluctuation notification failed: \(error)")
            }
        }
    }

    // GOTCHA: must return .banner; otherwise active-process suppression drops it.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
