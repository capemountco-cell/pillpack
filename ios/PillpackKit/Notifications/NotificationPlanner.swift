import Foundation

/// A local notification the app should have pending. Pure data so it can be tested without UIKit;
/// the app turns each into a UNNotificationRequest.
public struct PlannedNotification: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case dose
        case followUp = "follow_up"
        case snoozed
        case refill
    }

    public var id: String
    public var kind: Kind
    public var fireDate: Date
    public var title: String
    public var body: String
    /// Notifications for the same time are grouped into one thread.
    public var threadID: String
    /// Slot IDs (dose_events ids) this notification covers, for the Take/Skip/Snooze actions.
    public var slotIDs: [UUID]
    public var medicationIDs: [UUID]
}

public struct NotificationPrefs: Hashable, Sendable {
    /// iOS keeps at most 64 pending requests per app; stay under it with room to spare.
    public var budget: Int
    /// Show "Time for your medication" instead of names on the lock screen.
    public var hideNames: Bool
    /// Quiet hour for refill reminders (local hour, 0–23).
    public var refillHour: Int
    public var horizonDays: Int

    public init(budget: Int = 60, hideNames: Bool = false, refillHour: Int = 10, horizonDays: Int = 7) {
        self.budget = max(1, min(64, budget))
        self.hideNames = hideNames
        self.refillHour = refillHour
        self.horizonDays = horizonDays
    }
}

public enum NotificationPlanner {
    public static let doseCategory = "PILLPACK_DOSE"
    public static let refillCategory = "PILLPACK_REFILL"

    /// Plans every pending notification from scratch. Calling it again after any change
    /// (a dose logged, a schedule edited, a time-zone change) simply replaces the set.
    public static func plan(
        medications: [MedicationSpec],
        records: [DoseRecord],
        forecasts: [UUID: SupplyForecast] = [:],
        now: Date,
        calendar: Calendar,
        prefs: NotificationPrefs = NotificationPrefs()
    ) -> [PlannedNotification] {
        let active = medications.filter { !$0.isArchived && $0.reminders.enabled && $0.isScheduled }
        let end = now.addingTimeInterval(Double(prefs.horizonDays) * 86_400)
        let lookback = now.addingTimeInterval(-6 * 3600)
        let occurrences = ScheduleEngine.occurrences(for: active, from: lookback, to: end, calendar: calendar)
        var recordByID: [UUID: DoseRecord] = [:]
        for r in records where !r.isDeleted { recordByID[r.id] = r }
        let medByID = Dictionary(uniqueKeysWithValues: medications.map { ($0.id, $0) })

        var out: [PlannedNotification] = []

        // 1. Snoozed doses fire at their snooze time.
        var snoozedSlots = Set<UUID>()
        for o in occurrences {
            guard let r = recordByID[o.id], r.status == .snoozed, let until = r.snoozedUntil, until > now,
                  let med = medByID[o.medicationID] else { continue }
            snoozedSlots.insert(o.id)
            out.append(PlannedNotification(
                id: "snooze|\(o.id.uuidString)",
                kind: .snoozed,
                fireDate: until,
                title: prefs.hideNames ? "Reminder" : "Reminder: \(med.name)",
                body: prefs.hideNames ? "A snoozed dose is ready to log." : doseLine(med, amount: o.amount),
                threadID: "dose",
                slotIDs: [o.id],
                medicationIDs: [med.id]))
        }

        // 2. Doses not yet logged, grouped by the minute they are due.
        let open = occurrences.filter { recordByID[$0.id] == nil && !snoozedSlots.contains($0.id) }
        let groups = Dictionary(grouping: open) { Int($0.scheduledAt.timeIntervalSince1970 / 60) }
        for (minute, group) in groups.sorted(by: { $0.key < $1.key }) {
            let fire = Date(timeIntervalSince1970: Double(minute) * 60)
            let meds = group.compactMap { medByID[$0.medicationID] }
            guard !meds.isEmpty else { continue }
            let sorted = group.sorted { (medByID[$0.medicationID]?.name ?? "") < (medByID[$1.medicationID]?.name ?? "") }
            let (title, body) = content(for: sorted, meds: medByID, hideNames: prefs.hideNames)
            if fire > now {
                out.append(PlannedNotification(
                    id: "dose|\(minute)", kind: .dose, fireDate: fire, title: title, body: body,
                    threadID: "dose", slotIDs: sorted.map(\.id), medicationIDs: sorted.map(\.medicationID)))
            }
            // Follow-up: the shortest follow-up among the group's medicines.
            let followMinutes = meds.compactMap(\.reminders.followUpMinutes).min()
            if let f = followMinutes {
                let followFire = fire.addingTimeInterval(Double(f) * 60)
                if followFire > now {
                    out.append(PlannedNotification(
                        id: "follow|\(minute)", kind: .followUp, fireDate: followFire,
                        title: prefs.hideNames ? "Still to log" : "Did you take \(ListFormatterLite.join(sorted.compactMap { medByID[$0.medicationID]?.name }))?",
                        body: "Tap to mark it taken, skip it, or snooze.",
                        threadID: "dose", slotIDs: sorted.map(\.id), medicationIDs: sorted.map(\.medicationID)))
                }
            }
        }

        // 3. Refill reminders: one per low medicine, at the next refill hour.
        var refills: [PlannedNotification] = []
        for med in medications where !med.isArchived && med.inventoryEnabled && med.reminders.refillReminders {
            guard let f = forecasts[med.id], f.isLow else { continue }
            let fire = nextHour(prefs.refillHour, after: now, calendar: calendar)
            let days = f.daysRemaining.map { Int($0.rounded(.down)) }
            let body: String
            if f.isEmpty { body = "You may be out. Time to arrange a refill." }
            else if let d = days { body = d <= 1 ? "About a day left. Time to arrange a refill." : "About \(d) days left. Time to arrange a refill." }
            else { body = "Running low. Time to arrange a refill." }
            refills.append(PlannedNotification(
                id: "refill|\(med.id.uuidString)|\(LocalDate(fire, calendar: calendar))",
                kind: .refill, fireDate: fire,
                title: prefs.hideNames ? "Refill reminder" : "Refill \(med.name)",
                body: body, threadID: "refill", slotIDs: [], medicationIDs: [med.id]))
        }

        // Keep the soonest within budget, reserving a few slots for refill reminders.
        let reserved = min(refills.count, 4)
        let doses = out.sorted { ($0.fireDate, $0.id) < ($1.fireDate, $1.id) }.prefix(prefs.budget - reserved)
        let combined = Array(doses) + refills.sorted { $0.fireDate < $1.fireDate }.prefix(reserved)
        return combined.sorted { ($0.fireDate, $0.id) < ($1.fireDate, $1.id) }
    }

    static func doseLine(_ med: MedicationSpec, amount: Double) -> String {
        var parts = ["\(amount.cleanString) \(unit(med.doseUnit, amount))"]
        if !med.strengthText.isEmpty { parts.append(med.strengthText) }
        if let food = med.foodInstruction.shortLabel { parts.append(food.lowercased()) }
        return "\(med.name): " + parts.joined(separator: " · ")
    }

    static func unit(_ u: String, _ amount: Double) -> String {
        guard amount != 1, !u.isEmpty, !u.hasSuffix("s"), u != "mL", u.count > 2 else { return u }
        return u + "s"
    }

    static func content(for group: [DoseOccurrence], meds: [UUID: MedicationSpec], hideNames: Bool) -> (String, String) {
        if hideNames {
            return ("Time for your medication", group.count == 1 ? "1 dose is due." : "\(group.count) doses are due.")
        }
        if group.count == 1, let o = group.first, let med = meds[o.medicationID] {
            return ("Time for \(med.name)", doseLine(med, amount: o.amount))
        }
        let names = group.compactMap { meds[$0.medicationID]?.name }
        return ("\(group.count) medicines due", ListFormatterLite.join(names))
    }

    static func nextHour(_ hour: Int, after date: Date, calendar: Calendar) -> Date {
        let today = LocalDate(date, calendar: calendar)
        let candidate = ScheduleEngine.instant(day: today, time: DoseTime(hour: hour, minute: 0), calendar: calendar)
        if candidate > date.addingTimeInterval(60) { return candidate }
        return ScheduleEngine.instant(day: today.adding(days: 1), time: DoseTime(hour: hour, minute: 0), calendar: calendar)
    }
}
