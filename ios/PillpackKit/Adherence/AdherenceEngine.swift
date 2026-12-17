import Foundation

/// The resolved state of one scheduled dose at a moment in time.
public enum SlotState: Hashable, Sendable {
    case upcoming
    case due
    case snoozed(until: Date)
    case taken(at: Date, onTime: Bool)
    case skipped
    case missed

    public var isResolved: Bool {
        switch self {
        case .taken, .skipped, .missed: return true
        default: return false
        }
    }

    public var label: String {
        switch self {
        case .upcoming: return "Upcoming"
        case .due: return "Due now"
        case .snoozed: return "Snoozed"
        case .taken(_, let onTime): return onTime ? "Taken" : "Taken late"
        case .skipped: return "Skipped"
        case .missed: return "Missed"
        }
    }
}

/// A scheduled dose together with what happened to it.
public struct ResolvedDose: Hashable, Sendable, Identifiable {
    public var occurrence: DoseOccurrence
    public var record: DoseRecord?
    public var state: SlotState
    public var id: UUID { occurrence.id }
}

public struct AdherenceSummary: Hashable, Sendable {
    public var taken: Int = 0
    public var takenOnTime: Int = 0
    public var skipped: Int = 0
    public var missed: Int = 0
    /// Due, snoozed or upcoming: not yet counted either way.
    public var pending: Int = 0

    public init() {}

    /// Doses whose outcome is known.
    public var resolved: Int { taken + skipped + missed }
    /// Taken ÷ (taken + skipped + missed). nil when nothing is resolved yet.
    public var rate: Double? { resolved == 0 ? nil : Double(taken) / Double(resolved) }
    public var onTimeRate: Double? { taken == 0 ? nil : Double(takenOnTime) / Double(taken) }
    public var total: Int { resolved + pending }

    public mutating func add(_ state: SlotState) {
        switch state {
        case .taken(_, let onTime):
            taken += 1
            if onTime { takenOnTime += 1 }
        case .skipped: skipped += 1
        case .missed: missed += 1
        case .due, .snoozed, .upcoming: pending += 1
        }
    }

    public static func + (l: AdherenceSummary, r: AdherenceSummary) -> AdherenceSummary {
        var s = l
        s.taken += r.taken
        s.takenOnTime += r.takenOnTime
        s.skipped += r.skipped
        s.missed += r.missed
        s.pending += r.pending
        return s
    }
}

public struct AdherencePolicy: Hashable, Sendable {
    /// A dose with no record becomes "missed" this long after its scheduled time.
    public var missedAfter: TimeInterval
    /// A dose taken within this window of its time counts as on time.
    public var onTimeWindow: TimeInterval

    public init(missedAfter: TimeInterval = 4 * 3600, onTimeWindow: TimeInterval = 3600) {
        self.missedAfter = missedAfter
        self.onTimeWindow = onTimeWindow
    }

    public static let standard = AdherencePolicy()
}

public enum AdherenceEngine {
    /// What state is this dose in at `now`, given its record (if any)?
    public static func state(of occurrence: DoseOccurrence, record: DoseRecord?, now: Date, policy: AdherencePolicy = .standard) -> SlotState {
        if let r = record, !r.isDeleted {
            switch r.status {
            case .taken:
                let at = r.takenAt ?? r.loggedAt
                return .taken(at: at, onTime: abs(at.timeIntervalSince(occurrence.scheduledAt)) <= policy.onTimeWindow)
            case .skipped:
                return .skipped
            case .missed:
                return .missed
            case .snoozed:
                if let until = r.snoozedUntil, until > now { return .snoozed(until: until) }
                return now.timeIntervalSince(occurrence.scheduledAt) > policy.missedAfter ? .missed : .due
            }
        }
        if occurrence.scheduledAt > now { return .upcoming }
        return now.timeIntervalSince(occurrence.scheduledAt) > policy.missedAfter ? .missed : .due
    }

    /// Joins occurrences with records by slot ID.
    public static func resolve(_ occurrences: [DoseOccurrence], records: [DoseRecord], now: Date, policy: AdherencePolicy = .standard) -> [ResolvedDose] {
        var byID: [UUID: DoseRecord] = [:]
        for r in records where !r.isDeleted {
            // If somehow two records exist for one slot, the most recently logged wins.
            if let existing = byID[r.id], existing.loggedAt > r.loggedAt { continue }
            byID[r.id] = r
        }
        return occurrences.map { o in
            let r = byID[o.id]
            return ResolvedDose(occurrence: o, record: r, state: state(of: o, record: r, now: now, policy: policy))
        }
    }

    public static func summarize(_ resolved: [ResolvedDose]) -> AdherenceSummary {
        var s = AdherenceSummary()
        for d in resolved { s.add(d.state) }
        return s
    }

    /// Per-day summaries keyed by local day.
    public static func byDay(_ resolved: [ResolvedDose]) -> [LocalDate: AdherenceSummary] {
        var out: [LocalDate: AdherenceSummary] = [:]
        for d in resolved { out[d.occurrence.day, default: AdherenceSummary()].add(d.state) }
        return out
    }

    public static func byMedication(_ resolved: [ResolvedDose]) -> [UUID: AdherenceSummary] {
        var out: [UUID: AdherenceSummary] = [:]
        for d in resolved { out[d.occurrence.medicationID, default: AdherenceSummary()].add(d.state) }
        return out
    }

    /// Per weekday (1 = Sunday ... 7 = Saturday).
    public static func byWeekday(_ resolved: [ResolvedDose]) -> [Int: AdherenceSummary] {
        var out: [Int: AdherenceSummary] = [:]
        for d in resolved { out[d.occurrence.day.weekday, default: AdherenceSummary()].add(d.state) }
        return out
    }

    public enum DayPart: String, CaseIterable, Sendable {
        case night, morning, afternoon, evening

        public init(minutes: Int) {
            switch minutes {
            case 300..<720: self = .morning
            case 720..<1020: self = .afternoon
            case 1020..<1320: self = .evening
            default: self = .night
            }
        }

        public var displayName: String { rawValue.capitalized }
    }

    public static func byDayPart(_ resolved: [ResolvedDose]) -> [DayPart: AdherenceSummary] {
        var out: [DayPart: AdherenceSummary] = [:]
        for d in resolved { out[DayPart(minutes: d.occurrence.time.minutesFromMidnight), default: AdherenceSummary()].add(d.state) }
        return out
    }

    /// Consecutive days, ending today (or yesterday if today is still in progress), on which every
    /// resolved dose was taken. Days with nothing scheduled neither break nor extend the streak.
    public static func currentStreak(byDay: [LocalDate: AdherenceSummary], today: LocalDate) -> Int {
        var streak = 0
        var day = today
        if let s = byDay[today], s.pending > 0 || s.resolved == 0 { day = today.adding(days: -1) }
        var gapGuard = 0
        while gapGuard < 3660 {
            gapGuard += 1
            guard let s = byDay[day] else {
                // Nothing scheduled that day (e.g. every-other-day): skip over it.
                if byDay.keys.contains(where: { $0 < day }) {
                    day = day.adding(days: -1)
                    continue
                }
                break
            }
            if s.resolved > 0 && s.taken == s.resolved && s.pending == 0 {
                streak += 1
                day = day.adding(days: -1)
            } else if s.resolved == 0 {
                day = day.adding(days: -1)
            } else {
                break
            }
        }
        return streak
    }
}
