import UIKit
import UserNotifications

/// "Same time tomorrow?" The page says what and when, the iPhone reminds by itself: no server, no account.
@MainActor
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Reminders()
    private static let prefix = "daily-"
    private let center = UNUserNotificationCenter.current()

    /// `moments` are written as "2026-12-25T18:40". There is no time zone on purpose: 18:40 stays 18:40, wherever the learner is.
    func set(title: String, text: String, moments: [String]) async -> Bool {
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        await clear()
        for moment in moments.prefix(60) {
            let numbers = moment.split { !$0.isNumber }.compactMap { Int($0) }
            guard numbers.count == 5 else { continue }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = text
            content.sound = .default
            content.threadIdentifier = "daily"
            let when = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4])
            try? await center.add(UNNotificationRequest(identifier: Self.prefix + moment, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
        return true
    }

    func clear() async {
        let mine = await pending()
        center.removePendingNotificationRequests(withIdentifiers: mine)
    }

    /// The day counts already: nothing more before its end. The moments sort like words.
    func quiet(before end: String) async {
        let mine = await pending()
        center.removePendingNotificationRequests(withIdentifiers: mine.filter { $0 < Self.prefix + end })
    }

    /// Takes away the ones that have been shown.
    func tidy() { center.removeAllDeliveredNotifications() }

    private func pending() async -> [String] { await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.prefix) } }

    /// Somebody who is studying right now is not told to study.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [] }
}
