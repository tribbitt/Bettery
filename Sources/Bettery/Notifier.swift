import Foundation
import UserNotifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    // current() throws outside an app bundle, such as in .build/debug/Bettery.
    private let center = Bundle.main.bundleURL.pathExtension == "app" ? UNUserNotificationCenter.current() : nil

    // Fixed identifiers: a new notification replaces the one before it.
    private enum Identifier {
        static let lowPowerMode = "lowPowerMode"
        static let rapidChanges = "rapidChanges"
    }

    private override init() {
        super.init()
        // GOTCHA: delegate must be set before any notification arrives, else
        // LSUIElement's "active-enough" state silently suppresses the banner.
        center?.delegate = self
    }

    func requestAuthorization() {
        center?.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                logger.error("cannot ask to send notifications: \(error.localizedDescription, privacy: .public)")
            } else if !granted {
                logger.notice("notifications are not allowed")
            }
        }
    }

    // Used to show a row in the menu when macOS has Bettery blocked, because
    // notifications then fail silently. Completes on main.
    func checkAuthorizationStatus(completion: @escaping (UNAuthorizationStatus) -> Void) {
        center?.getNotificationSettings { settings in
            DispatchQueue.main.async {
                completion(settings.authorizationStatus)
            }
        }
    }

    func notifyToggle(saverOn: Bool) {
        send(Identifier.lowPowerMode,
             title: saverOn ? "Low Power Mode On" : "Low Power Mode Off",
             body: "Automatic Energy Mode turned \(saverOn ? "on" : "off") Low Power Mode.")
    }

    func notifyFluctuation() {
        send(Identifier.rapidChanges,
             title: "Low Power Mode Changes Often",
             body: "CPU or GPU use goes up and down around your thresholds.")
    }

    private func send(_ identifier: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        // The user has nothing to do, so it must not light up the screen or break a Focus.
        content.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center?.add(request) { error in
            guard let error else { return }
            logger.error("cannot send a notification: \(error.localizedDescription, privacy: .public)")
        }
    }

    // GOTCHA: must return .banner; otherwise active-process suppression drops it.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
