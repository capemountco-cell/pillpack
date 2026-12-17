import Foundation
import UserNotifications

/// Turns NotificationPlanner output into local notifications. The plan is rebuilt from scratch
/// after every change, so reminders always match the current schedule, time zone and what has
/// already been logged. Standard (not critical) alerts: Pillpack never claims it can break
/// through Do Not Disturb or Focus.
@MainActor
final class NotificationService {
    static let takeAction = "PILLPACK_TAKE"
    static let skipAction = "PILLPACK_SKIP"
    static let snoozeAction = "PILLPACK_SNOOZE"

    private let center = UNUserNotificationCenter.current()
    private(set) var authorization: UNAuthorizationStatus = .notDetermined

    func registerCategories() {
        let take = UNNotificationAction(identifier: Self.takeAction, title: "Taken", options: [], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        let snooze = UNNotificationAction(identifier: Self.snoozeAction, title: "Snooze", options: [], icon: UNNotificationActionIcon(systemImageName: "clock.arrow.circlepath"))
        let skip = UNNotificationAction(identifier: Self.skipAction, title: "Skip", options: [.destructive], icon: UNNotificationActionIcon(systemImageName: "forward"))
        let dose = UNNotificationCategory(identifier: NotificationPlanner.doseCategory, actions: [take, snooze, skip], intentIdentifiers: [],
                                          hiddenPreviewsBodyPlaceholder: "Medication reminder", options: [.customDismissAction])
        let refill = UNNotificationCategory(identifier: NotificationPlanner.refillCategory, actions: [], intentIdentifiers: [], options: [])
        center.setNotificationCategories([dose, refill])
    }

    func refreshAuthorization() async {
        authorization = await center.notificationSettings().authorizationStatus
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await refreshAuthorization()
        return granted
    }

    func apply(_ plan: [PlannedNotification]) async {
        await refreshAuthorization()
        guard authorization == .authorized || authorization == .provisional || authorization == .ephemeral else { return }
        let pending = await center.pendingNotificationRequests()
        let ours = pending.map(\.identifier).filter { id in ["dose|", "follow|", "snooze|", "refill|"].contains { id.hasPrefix($0) } }
        let wanted = Set(plan.map(\.id))
        center.removePendingNotificationRequests(withIdentifiers: ours.filter { !wanted.contains($0) })
        for n in plan {
            let content = UNMutableNotificationContent()
            content.title = n.title
            content.body = n.body
            content.sound = .default
            content.threadIdentifier = n.threadID
            content.categoryIdentifier = n.kind == .refill ? NotificationPlanner.refillCategory : NotificationPlanner.doseCategory
            content.interruptionLevel = .active
            content.userInfo = [
                "slots": n.slotIDs.map(\.uuidString),
                "meds": n.medicationIDs.map(\.uuidString),
                "kind": n.kind.rawValue,
            ]
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: n.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            // Adding a request with an existing identifier replaces it.
            try? await center.add(UNNotificationRequest(identifier: n.id, content: content, trigger: trigger))
        }
    }

    /// Removes delivered notifications for doses that have been logged.
    func clearDelivered(slots: Set<UUID>) async {
        let delivered = await center.deliveredNotifications()
        let ids = delivered.filter { n in
            let s = (n.request.content.userInfo["slots"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
            return !s.isEmpty && s.allSatisfy { slots.contains($0) }
        }.map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func removeAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }
}
