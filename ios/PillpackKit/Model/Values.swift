import Foundation

// Value types shared by the app, the widget extension, App Intents and the tests.
// Raw values match the database check constraints (snake_case).

public enum MedicationForm: String, Codable, CaseIterable, Sendable, Identifiable {
    case tablet, capsule, softgel, liquid, injection, inhaler, patch, topical, drops, spray, powder, other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tablet: return "Tablet"
        case .capsule: return "Capsule"
        case .softgel: return "Softgel"
        case .liquid: return "Liquid"
        case .injection: return "Injection"
        case .inhaler: return "Inhaler"
        case .patch: return "Patch"
        case .topical: return "Cream or gel"
        case .drops: return "Drops"
        case .spray: return "Spray"
        case .powder: return "Powder"
        case .other: return "Other"
        }
    }

    /// The unit a single dose is usually counted in.
    public var defaultDoseUnit: String {
        switch self {
        case .tablet: return "tablet"
        case .capsule, .softgel: return "capsule"
        case .liquid: return "mL"
        case .injection: return "injection"
        case .inhaler: return "puff"
        case .patch: return "patch"
        case .topical: return "application"
        case .drops: return "drop"
        case .spray: return "spray"
        case .powder: return "scoop"
        case .other: return "dose"
        }
    }

    /// Solid oral forms are drawn as pills with a shape; others get their own illustration.
    public var isPill: Bool { self == .tablet || self == .capsule || self == .softgel }
}

public enum PillShape: String, Codable, CaseIterable, Sendable, Identifiable {
    case round, oval, oblong, capsule, diamond, square, triangle, hexagon

    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

public enum FoodInstruction: String, Codable, CaseIterable, Sendable, Identifiable {
    case none
    case withFood = "with_food"
    case withoutFood = "without_food"
    case beforeMeal = "before_meal"
    case afterMeal = "after_meal"
    case emptyStomach = "empty_stomach"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "No food instructions"
        case .withFood: return "Take with food"
        case .withoutFood: return "Take without food"
        case .beforeMeal: return "Before a meal"
        case .afterMeal: return "After a meal"
        case .emptyStomach: return "On an empty stomach"
        }
    }

    public var shortLabel: String? {
        switch self {
        case .none: return nil
        case .withFood: return "With food"
        case .withoutFood: return "No food"
        case .beforeMeal: return "Before meal"
        case .afterMeal: return "After meal"
        case .emptyStomach: return "Empty stomach"
        }
    }
}

public enum MedicationCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case medication, vitamin, supplement
    public var id: String { rawValue }
    public var displayName: String { rawValue.capitalized }
}

/// What the person recorded for a dose. `pending`-like states are derived, never stored.
public enum DoseStatus: String, Codable, CaseIterable, Sendable {
    case taken, skipped, snoozed, missed
}

public enum DoseSource: String, Codable, Sendable {
    case app, notification, widget, siri, `import`
}

/// A calendar day without a time or time zone ("2026-12-17").
public struct LocalDate: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    public init?(string: String) {
        let parts = string.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// Days since a fixed epoch, independent of time zones and daylight saving.
    public var dayNumber: Int {
        // Fliegel & Van Flandern Julian Day Number for the Gregorian calendar.
        let a = (14 - month) / 12
        let y = year + 4800 - a
        let m = month + 12 * a - 3
        return day + (153 * m + 2) / 5 + 365 * y + y / 4 - y / 100 + y / 400 - 32045
    }

    public init(dayNumber jdn: Int) {
        let a = jdn + 32044
        let b = (4 * a + 3) / 146097
        let c = a - 146097 * b / 4
        let d = (4 * c + 3) / 1461
        let e = c - 1461 * d / 4
        let m = (5 * e + 2) / 153
        self.init(year: 100 * b + d - 4800 + m / 10, month: m + 3 - 12 * (m / 10), day: e - (153 * m + 2) / 5 + 1)
    }

    public func adding(days: Int) -> LocalDate { LocalDate(dayNumber: dayNumber + days) }
    public func days(until other: LocalDate) -> Int { other.dayNumber - dayNumber }

    /// 1 = Sunday ... 7 = Saturday (same as Calendar.weekday).
    public var weekday: Int {
        // JDN 0 was a Monday; (jdn + 1) % 7 == 0 for Sunday.
        ((dayNumber + 1) % 7 + 7) % 7 + 1
    }

    /// Midnight at the start of this day in the given calendar's time zone.
    public func startDate(in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
    }

    public static func < (l: LocalDate, r: LocalDate) -> Bool { l.dayNumber < r.dayNumber }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let d = LocalDate(string: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date \(s)"))
        }
        self = d
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// A time of day for a scheduled dose, with an optional amount override.
public struct DoseTime: Codable, Hashable, Sendable, Comparable, Identifiable {
    public var hour: Int
    public var minute: Int
    public var amount: Double?

    public init(hour: Int, minute: Int, amount: Double? = nil) {
        self.hour = max(0, min(23, hour))
        self.minute = max(0, min(59, minute))
        self.amount = amount
    }

    public var id: Int { hour * 60 + minute }
    public var minutesFromMidnight: Int { hour * 60 + minute }
    public var label: String { String(format: "%02d:%02d", hour, minute) }

    public static func < (l: DoseTime, r: DoseTime) -> Bool { l.minutesFromMidnight < r.minutesFromMidnight }
}

public enum ScheduleKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case daily
    case weekdays
    case interval
    case cycle
    case asNeeded = "as_needed"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .daily: return "Every day"
        case .weekdays: return "Specific days"
        case .interval: return "Every few days"
        case .cycle: return "On/off cycle"
        case .asNeeded: return "As needed"
        }
    }
}

public enum TimeZoneMode: String, Codable, Sendable, CaseIterable {
    /// Doses follow the wall clock wherever the person is (8:00 stays 8:00 after travelling).
    case floating
    /// Doses stay at the same moment in a fixed home time zone (for time-critical medicines).
    case fixed
}

/// How often and when a medication is taken.
public struct DoseSchedule: Codable, Hashable, Sendable {
    public var kind: ScheduleKind
    public var times: [DoseTime]
    /// Calendar weekdays (1 = Sunday ... 7 = Saturday) for `.weekdays`.
    public var weekdays: [Int]
    /// Every N days for `.interval` (2 = every other day).
    public var intervalDays: Int?
    /// Days on and off for `.cycle` (21 on / 7 off).
    public var cycleOnDays: Int?
    public var cycleOffDays: Int?
    /// Day the interval or cycle counts from. Defaults to the medication's start date.
    public var anchorDate: LocalDate?
    /// Alternating per-day amounts (e.g. 5 mg one day, 10 mg the next). Overrides time amounts.
    public var alternatingAmounts: [Double]
    public var timeZoneMode: TimeZoneMode
    public var fixedTimeZone: String?

    public init(
        kind: ScheduleKind = .daily,
        times: [DoseTime] = [DoseTime(hour: 8, minute: 0)],
        weekdays: [Int] = [],
        intervalDays: Int? = nil,
        cycleOnDays: Int? = nil,
        cycleOffDays: Int? = nil,
        anchorDate: LocalDate? = nil,
        alternatingAmounts: [Double] = [],
        timeZoneMode: TimeZoneMode = .floating,
        fixedTimeZone: String? = nil
    ) {
        self.kind = kind
        self.times = times
        self.weekdays = weekdays
        self.intervalDays = intervalDays
        self.cycleOnDays = cycleOnDays
        self.cycleOffDays = cycleOffDays
        self.anchorDate = anchorDate
        self.alternatingAmounts = alternatingAmounts
        self.timeZoneMode = timeZoneMode
        self.fixedTimeZone = fixedTimeZone
    }

    public static let asNeeded = DoseSchedule(kind: .asNeeded, times: [])

    /// Sorted, de-duplicated times (two doses at the same minute would share a slot).
    public var normalizedTimes: [DoseTime] {
        var seen = Set<Int>()
        return times.sorted().filter { seen.insert($0.minutesFromMidnight).inserted }
    }

    /// Times spaced every `hours` hours between `start` and `end` (inclusive), e.g. every 8 hours from 06:00.
    public static func everyHours(_ hours: Int, from start: DoseTime, until endHour: Int = 23) -> [DoseTime] {
        guard hours > 0 else { return [start] }
        var out: [DoseTime] = []
        var minutes = start.minutesFromMidnight
        while minutes <= endHour * 60 + 59 && out.count < 24 {
            out.append(DoseTime(hour: minutes / 60, minute: minutes % 60))
            minutes += hours * 60
        }
        return out
    }

    /// A one-line human description ("Every day at 08:00 and 20:00").
    public func summary(using formatTime: (DoseTime) -> String = { $0.label }) -> String {
        let t = normalizedTimes.map(formatTime)
        let timeText = t.isEmpty ? "" : " at " + ListFormatterLite.join(t)
        switch kind {
        case .asNeeded: return "As needed"
        case .daily: return "Every day" + timeText
        case .weekdays:
            let names = weekdays.sorted().compactMap { Weekday.shortName($0) }
            return (names.count == 7 ? "Every day" : ListFormatterLite.join(names)) + timeText
        case .interval:
            let n = intervalDays ?? 1
            return (n == 2 ? "Every other day" : n == 1 ? "Every day" : "Every \(n) days") + timeText
        case .cycle:
            return "\(cycleOnDays ?? 21) days on, \(cycleOffDays ?? 7) off" + timeText
        }
    }
}

public enum Weekday {
    public static func shortName(_ weekday: Int) -> String? {
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        return (1...7).contains(weekday) ? names[weekday - 1] : nil
    }

    public static func name(_ weekday: Int) -> String? {
        let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        return (1...7).contains(weekday) ? names[weekday - 1] : nil
    }
}

public enum ListFormatterLite {
    public static func join(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}

/// A schedule that applied up to and including `until`. Keeping these means changing a schedule
/// never rewrites history: past days are always judged against the schedule in force then.
public struct ScheduleVersion: Codable, Hashable, Sendable {
    public var schedule: DoseSchedule
    public var until: LocalDate

    public init(schedule: DoseSchedule, until: LocalDate) {
        self.schedule = schedule
        self.until = until
    }
}

/// Per-medication reminder preferences.
public struct ReminderSettings: Codable, Hashable, Sendable {
    public var enabled: Bool
    /// A second nudge this many minutes after the dose if it is still not logged. nil = off.
    public var followUpMinutes: Int?
    public var snoozeMinutes: Int
    public var refillReminders: Bool

    public init(enabled: Bool = true, followUpMinutes: Int? = 30, snoozeMinutes: Int = 10, refillReminders: Bool = true) {
        self.enabled = enabled
        self.followUpMinutes = followUpMinutes
        self.snoozeMinutes = snoozeMinutes
        self.refillReminders = refillReminders
    }
}

/// The scheduling-relevant facts about one medication (a plain value copy of the stored model).
public struct MedicationSpec: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var strengthText: String
    public var doseAmount: Double
    public var doseUnit: String
    public var form: MedicationForm
    public var isPRN: Bool
    public var startDate: LocalDate?
    public var endDate: LocalDate?
    public var isArchived: Bool
    public var schedule: DoseSchedule
    public var reminders: ReminderSettings
    public var inventoryEnabled: Bool
    public var lowStockDays: Int
    public var foodInstruction: FoodInstruction
    public var colorHex: String
    /// Earlier schedules, oldest first.
    public var scheduleHistory: [ScheduleVersion]

    public init(
        id: UUID = UUID(),
        name: String,
        strengthText: String = "",
        doseAmount: Double = 1,
        doseUnit: String = "tablet",
        form: MedicationForm = .tablet,
        isPRN: Bool = false,
        startDate: LocalDate? = nil,
        endDate: LocalDate? = nil,
        isArchived: Bool = false,
        schedule: DoseSchedule = DoseSchedule(),
        reminders: ReminderSettings = ReminderSettings(),
        inventoryEnabled: Bool = false,
        lowStockDays: Int = 7,
        foodInstruction: FoodInstruction = .none,
        colorHex: String = "#F4A7B9",
        scheduleHistory: [ScheduleVersion] = []
    ) {
        self.id = id
        self.name = name
        self.strengthText = strengthText
        self.doseAmount = doseAmount
        self.doseUnit = doseUnit
        self.form = form
        self.isPRN = isPRN
        self.startDate = startDate
        self.endDate = endDate
        self.isArchived = isArchived
        self.schedule = schedule
        self.reminders = reminders
        self.inventoryEnabled = inventoryEnabled
        self.lowStockDays = lowStockDays
        self.foodInstruction = foodInstruction
        self.colorHex = colorHex
        self.scheduleHistory = scheduleHistory
    }

    /// Replaces the schedule from `today` on, keeping the old one for the days before.
    public mutating func changeSchedule(to new: DoseSchedule, today: LocalDate) {
        var old = schedule
        if old.anchorDate == nil { old.anchorDate = startDate }
        let lastOldDay = today.adding(days: -1)
        let previousEnd = scheduleHistory.last?.until
        let oldEverApplied = (startDate.map { $0 <= lastOldDay } ?? true) && (previousEnd.map { $0 < lastOldDay } ?? true)
        if oldEverApplied && old != new {
            scheduleHistory.append(ScheduleVersion(schedule: old, until: lastOldDay))
        }
        schedule = new
    }

    public var isScheduled: Bool { !isPRN && schedule.kind != .asNeeded && !schedule.normalizedTimes.isEmpty }
}

/// A plain value copy of a recorded dose.
public struct DoseRecord: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var medicationID: UUID
    public var scheduledFor: Date?
    public var status: DoseStatus
    public var takenAt: Date?
    public var amount: Double?
    public var snoozedUntil: Date?
    public var loggedAt: Date
    public var isDeleted: Bool

    public init(id: UUID, medicationID: UUID, scheduledFor: Date?, status: DoseStatus, takenAt: Date? = nil,
                amount: Double? = nil, snoozedUntil: Date? = nil, loggedAt: Date = Date(), isDeleted: Bool = false) {
        self.id = id
        self.medicationID = medicationID
        self.scheduledFor = scheduledFor
        self.status = status
        self.takenAt = takenAt
        self.amount = amount
        self.snoozedUntil = snoozedUntil
        self.loggedAt = loggedAt
        self.isDeleted = isDeleted
    }

    /// When the dose happened for timeline and analytics purposes.
    public var effectiveDate: Date { takenAt ?? scheduledFor ?? loggedAt }
}

/// A plain value copy of an inventory ledger row.
public struct InventoryEntry: Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case initial, refill, dose, adjustment }

    public var id: UUID
    public var medicationID: UUID
    public var delta: Double
    public var kind: Kind
    public var occurredAt: Date
    public var isDeleted: Bool

    public init(id: UUID = UUID(), medicationID: UUID, delta: Double, kind: Kind, occurredAt: Date, isDeleted: Bool = false) {
        self.id = id
        self.medicationID = medicationID
        self.delta = delta
        self.kind = kind
        self.occurredAt = occurredAt
        self.isDeleted = isDeleted
    }
}

public extension Double {
    /// "1", "0.5", "2.25" without trailing zeros.
    var cleanString: String {
        if self == rounded() { return String(Int(self)) }
        var s = String(format: "%.2f", self)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}
