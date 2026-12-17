import Foundation

/// One expected dose of a scheduled medication.
public struct DoseOccurrence: Hashable, Sendable, Identifiable {
    /// Deterministic slot ID (see DoseKey).
    public var id: UUID
    public var medicationID: UUID
    public var scheduledAt: Date
    public var day: LocalDate
    public var time: DoseTime
    public var amount: Double

    public init(id: UUID, medicationID: UUID, scheduledAt: Date, day: LocalDate, time: DoseTime, amount: Double) {
        self.id = id
        self.medicationID = medicationID
        self.scheduledAt = scheduledAt
        self.day = day
        self.time = time
        self.amount = amount
    }
}

/// Expands schedules into concrete dose times.
///
/// Time zones: a `.floating` schedule follows the wall clock in the calendar passed in (normally
/// the device's current time zone), so 08:00 stays 08:00 after travel. A `.fixed` schedule is
/// evaluated in its own time zone, so the dose stays at the same instant.
/// Daylight saving: a wall time that does not exist on a spring-forward day moves to the first
/// valid time after it; a repeated time on a fall-back day uses its first occurrence.
public enum ScheduleEngine {
    public static func calendar(for schedule: DoseSchedule, base: Calendar) -> Calendar {
        guard schedule.timeZoneMode == .fixed,
              let id = schedule.fixedTimeZone,
              let tz = TimeZone(identifier: id) else { return base }
        var cal = base
        cal.timeZone = tz
        return cal
    }

    /// Does the schedule call for doses on this local day?
    public static func applies(_ med: MedicationSpec, on day: LocalDate) -> Bool {
        guard med.isScheduled else { return false }
        if let start = med.startDate, day < start { return false }
        if let end = med.endDate, day > end { return false }
        let s = med.schedule
        let anchor = s.anchorDate ?? med.startDate
        switch s.kind {
        case .asNeeded:
            return false
        case .daily:
            return true
        case .weekdays:
            return s.weekdays.contains(day.weekday)
        case .interval:
            let n = max(1, s.intervalDays ?? 1)
            guard let anchor else { return true }
            let d = anchor.days(until: day)
            return d >= 0 && d % n == 0
        case .cycle:
            let on = max(1, s.cycleOnDays ?? 21)
            let off = max(0, s.cycleOffDays ?? 7)
            guard let anchor else { return true }
            let d = anchor.days(until: day)
            guard d >= 0 else { return false }
            return d % (on + off) < on
        }
    }

    /// The amount for a dose on a given day (alternating schedules rotate per scheduled day).
    public static func amount(for med: MedicationSpec, time: DoseTime, on day: LocalDate) -> Double {
        let alternating = med.schedule.alternatingAmounts.filter { $0 > 0 }
        if !alternating.isEmpty {
            let anchor = med.schedule.anchorDate ?? med.startDate ?? day
            var index = anchor.days(until: day)
            if med.schedule.kind == .interval { index /= max(1, med.schedule.intervalDays ?? 1) }
            let count = alternating.count
            return alternating[((index % count) + count) % count]
        }
        return time.amount ?? med.doseAmount
    }

    /// The instant of a wall-clock time on a local day in the given calendar.
    public static func instant(day: LocalDate, time: DoseTime, calendar: Calendar) -> Date {
        var c = DateComponents()
        c.year = day.year
        c.month = day.month
        c.day = day.day
        c.hour = time.hour
        c.minute = time.minute
        if let d = calendar.date(from: c) {
            // Foundation may resolve a skipped (spring-forward) time backwards on some platforms;
            // normalise to "first valid moment at or after the wall time".
            let check = calendar.dateComponents([.hour, .minute], from: d)
            if let h = check.hour, let m = check.minute, h * 60 + m < time.minutesFromMidnight,
               LocalDate(d, calendar: calendar) == day {
                let gap = time.minutesFromMidnight - (h * 60 + m)
                return d.addingTimeInterval(TimeInterval(gap * 60))
            }
            return d
        }
        return day.startDate(in: calendar).addingTimeInterval(TimeInterval(time.minutesFromMidnight * 60))
    }

    /// The medication split into one spec per schedule version, each limited to its own days.
    public static func segments(_ med: MedicationSpec) -> [MedicationSpec] {
        guard !med.scheduleHistory.isEmpty else { return [med] }
        var out: [MedicationSpec] = []
        var from: LocalDate? = med.startDate
        func segment(_ schedule: DoseSchedule, from: LocalDate?, until: LocalDate?) -> MedicationSpec? {
            var s = med
            s.scheduleHistory = []
            s.schedule = schedule
            // Keep the original anchor so intervals and alternating amounts do not shift.
            if s.schedule.anchorDate == nil { s.schedule.anchorDate = med.startDate }
            s.startDate = from
            if let until { s.endDate = med.endDate.map { min($0, until) } ?? until }
            if let a = s.startDate, let b = s.endDate, b < a { return nil }
            return s
        }
        for v in med.scheduleHistory.sorted(by: { $0.until < $1.until }) {
            if let s = segment(v.schedule, from: from, until: v.until) { out.append(s) }
            let next = v.until.adding(days: 1)
            from = from.map { max($0, next) } ?? next
        }
        if let s = segment(med.schedule, from: from, until: nil) { out.append(s) }
        return out
    }

    /// All doses for one medication whose scheduled instant falls in [start, end).
    public static func occurrences(for med: MedicationSpec, from start: Date, to end: Date, calendar base: Calendar) -> [DoseOccurrence] {
        if !med.scheduleHistory.isEmpty {
            guard !med.isArchived else { return [] }
            return segments(med).flatMap { occurrences(for: $0, from: start, to: end, calendar: base) }.sorted { $0.scheduledAt < $1.scheduledAt }
        }
        guard med.isScheduled, !med.isArchived, start < end else { return [] }
        let cal = calendar(for: med.schedule, base: base)
        // Pad by a day on each side: in a fixed time zone the local day can differ from the device's.
        var day = LocalDate(start, calendar: cal).adding(days: -1)
        let last = LocalDate(end, calendar: cal).adding(days: 1)
        let times = med.schedule.normalizedTimes
        var out: [DoseOccurrence] = []
        var guardCount = 0
        while day <= last && guardCount < 3700 {
            guardCount += 1
            if applies(med, on: day) {
                for t in times {
                    let at = instant(day: day, time: t, calendar: cal)
                    guard at >= start && at < end else { continue }
                    out.append(DoseOccurrence(
                        id: DoseKey.slotID(medicationID: med.id, day: day, time: t),
                        medicationID: med.id,
                        scheduledAt: at,
                        day: day,
                        time: t,
                        amount: amount(for: med, time: t, on: day)
                    ))
                }
            }
            day = day.adding(days: 1)
        }
        return out.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    /// Doses for many medications, merged and sorted.
    public static func occurrences(for meds: [MedicationSpec], from start: Date, to end: Date, calendar: Calendar) -> [DoseOccurrence] {
        meds.flatMap { occurrences(for: $0, from: start, to: end, calendar: calendar) }
            .sorted { ($0.scheduledAt, $0.medicationID.uuidString) < ($1.scheduledAt, $1.medicationID.uuidString) }
    }

    /// The doses for the local day containing `date`.
    public static func occurrences(for meds: [MedicationSpec], onDayOf date: Date, calendar: Calendar) -> [DoseOccurrence] {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return occurrences(for: meds, from: start, to: end, calendar: calendar)
    }

    /// The next dose strictly after `date`, looking up to `horizonDays` ahead.
    public static func nextOccurrence(for med: MedicationSpec, after date: Date, calendar: Calendar, horizonDays: Int = 400) -> DoseOccurrence? {
        var windowStart = date.addingTimeInterval(1)
        for _ in 0..<max(1, horizonDays / 30) {
            let windowEnd = windowStart.addingTimeInterval(30 * 86_400)
            if let first = occurrences(for: med, from: windowStart, to: windowEnd, calendar: calendar).first { return first }
            windowStart = windowEnd
        }
        return nil
    }

    /// Average scheduled amount per day over the next `days` days (used for supply forecasts).
    public static func averageDailyAmount(for med: MedicationSpec, from date: Date, days: Int = 28, calendar: Calendar) -> Double {
        guard med.isScheduled, days > 0 else { return 0 }
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: days, to: start) else { return 0 }
        let total = occurrences(for: med, from: start, to: end, calendar: calendar).reduce(0) { $0 + $1.amount }
        return total / Double(days)
    }
}
