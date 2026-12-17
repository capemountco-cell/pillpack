import Foundation

/// A statistically derived observation. Never a diagnosis or a recommendation to change a dose.
public struct Insight: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case adherenceTrend = "trend"
        case adherencePattern = "adherence_pattern"
        case association = "correlation"
    }

    public enum Strength: String, Sendable {
        case weak, moderate, strong

        public init(effect: Double) {
            let a = abs(effect)
            self = a >= 0.8 ? .strong : a >= 0.5 ? .moderate : .weak
        }
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var detail: String
    /// Days of data behind it.
    public var sampleSize: Int
    public var pValue: Double?
    /// Benjamini–Hochberg adjusted p-value (false discovery rate) when many things were tested.
    public var qValue: Double?
    public var effectSize: Double?
    public var strength: Strength?
    /// Plain-language limits of this finding, always shown with it.
    public var caveats: [String]
}

/// A daily measurement series (mood, sleep hours, a symptom's severity, steps...).
public struct DailySeries: Hashable, Sendable {
    public var key: String
    public var name: String
    /// true when a higher value is better (mood, sleep), false for symptoms and pain.
    public var higherIsBetter: Bool
    public var unit: String
    public var values: [LocalDate: Double]

    public init(key: String, name: String, higherIsBetter: Bool, unit: String = "", values: [LocalDate: Double]) {
        self.key = key
        self.name = name
        self.higherIsBetter = higherIsBetter
        self.unit = unit
        self.values = values
    }
}

public enum InsightEngine {
    public static let minimumDays = 14
    public static let minimumGroup = 5
    public static let falseDiscoveryRate = 0.1

    public static let associationCaveats = [
        "This is an association in your own records, not proof that one thing caused the other.",
        "Other things (sleep, stress, illness, other medicines) can explain the same pattern.",
        "Talk to your clinician before changing how you take any medicine.",
    ]

    /// All insights for a period. `taken` holds, per medication, whether every scheduled dose
    /// was taken that day; `series` are the measurements to compare against.
    public static func insights(
        dailyAdherence: [LocalDate: AdherenceSummary],
        taken: [UUID: [LocalDate: Bool]],
        medicationNames: [UUID: String],
        series: [DailySeries],
        dayParts: [AdherenceEngine.DayPart: AdherenceSummary] = [:]
    ) -> [Insight] {
        var out: [Insight] = []
        if let t = adherenceTrend(dailyAdherence) { out.append(t) }
        if let p = dayPartPattern(dayParts) { out.append(p) }
        out.append(contentsOf: associations(taken: taken, medicationNames: medicationNames, series: series))
        return out
    }

    /// Is adherence improving or slipping? Linear regression of the daily rate over time.
    public static func adherenceTrend(_ daily: [LocalDate: AdherenceSummary]) -> Insight? {
        let days = daily.filter { $0.value.resolved > 0 }.sorted { $0.key < $1.key }
        guard days.count >= minimumDays, let first = days.first?.key else { return nil }
        let x = days.map { Double(first.days(until: $0.key)) }
        let y = days.map { $0.value.rate ?? 0 }
        guard let reg = Stats.linearRegression(x, y), let r = Stats.pearson(x, y),
              let p = Stats.correlationPValue(r: r, n: days.count) else { return nil }
        let perWeek = reg.slope * 7 * 100
        let overall = Double(days.reduce(0) { $0 + $1.value.taken }) / Double(max(1, days.reduce(0) { $0 + $1.value.resolved }))
        let steady = abs(perWeek) < 1 || p >= 0.05
        let title: String
        let detail: String
        if steady {
            title = "Adherence has been steady"
            detail = "You logged \(pct(overall)) of scheduled doses over \(days.count) days, with no clear upward or downward trend."
        } else if perWeek > 0 {
            title = "Adherence is improving"
            detail = "Your daily adherence has risen about \(String(format: "%.1f", perWeek)) points a week over \(days.count) days (now \(pct(overall)) overall)."
        } else {
            title = "Adherence has been slipping"
            detail = "Your daily adherence has fallen about \(String(format: "%.1f", -perWeek)) points a week over \(days.count) days (\(pct(overall)) overall). Reminders or a different dose time might help; your pharmacist can suggest options."
        }
        return Insight(id: "trend|adherence", kind: .adherenceTrend, title: title, detail: detail,
                       sampleSize: days.count, pValue: p, qValue: nil, effectSize: r, strength: steady ? nil : Insight.Strength(effect: r),
                       caveats: ["Based only on doses logged in Pillpack. Doses taken but not logged count as missed."])
    }

    /// Which part of the day is hardest? Only reported when the gap is meaningful.
    public static func dayPartPattern(_ parts: [AdherenceEngine.DayPart: AdherenceSummary]) -> Insight? {
        let usable = parts.filter { $0.value.resolved >= 10 }
        guard usable.count >= 2,
              let worst = usable.min(by: { ($0.value.rate ?? 1) < ($1.value.rate ?? 1) }),
              let best = usable.max(by: { ($0.value.rate ?? 0) < ($1.value.rate ?? 0) }),
              let wr = worst.value.rate, let br = best.value.rate, br - wr >= 0.15 else { return nil }
        return Insight(
            id: "pattern|daypart", kind: .adherencePattern,
            title: "\(worst.key.displayName) doses are the easiest to miss",
            detail: "You logged \(pct(wr)) of \(worst.key.displayName.lowercased()) doses, compared with \(pct(br)) in the \(best.key.displayName.lowercased()).",
            sampleSize: worst.value.resolved + best.value.resolved, pValue: nil, qValue: nil, effectSize: br - wr,
            strength: nil, caveats: ["A simple comparison of counts, not a statistical test."])
    }

    /// Compares each measurement on days a medicine was fully taken vs. not, same day and next day.
    /// Every comparison is counted for the false-discovery correction, so a long list of tests
    /// does not produce chance "findings".
    public static func associations(taken: [UUID: [LocalDate: Bool]], medicationNames: [UUID: String], series: [DailySeries]) -> [Insight] {
        struct Candidate {
            var id: String
            var med: String
            var s: DailySeries
            var lag: Int
            var test: Stats.TTest
            var meanTaken: Double
            var meanMissed: Double
            var n: Int
        }
        var candidates: [Candidate] = []
        for (medID, days) in taken.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let name = medicationNames[medID] else { continue }
            for s in series.sorted(by: { $0.key < $1.key }) {
                for lag in [0, 1] {
                    var a: [Double] = [], b: [Double] = []
                    for (day, took) in days {
                        guard let v = s.values[day.adding(days: lag)] else { continue }
                        if took { a.append(v) } else { b.append(v) }
                    }
                    guard a.count >= minimumGroup, b.count >= minimumGroup, a.count + b.count >= minimumDays,
                          let t = Stats.welchTTest(a, b), let ma = Stats.mean(a), let mb = Stats.mean(b) else { continue }
                    candidates.append(Candidate(id: "assoc|\(medID.uuidString)|\(s.key)|\(lag)", med: name, s: s, lag: lag,
                                                test: t, meanTaken: ma, meanMissed: mb, n: a.count + b.count))
                }
            }
        }
        let q = Stats.benjaminiHochberg(candidates.map(\.test.p))
        var out: [Insight] = []
        for (i, c) in candidates.enumerated() where q[i] <= falseDiscoveryRate && abs(c.test.effectSize) >= 0.3 {
            let better = (c.meanTaken > c.meanMissed) == c.s.higherIsBetter
            let when = c.lag == 0 ? "on days" : "the day after days"
            let unit = c.s.unit.isEmpty ? "" : " \(c.s.unit)"
            let title = better
                ? "\(c.s.name) tends to be better \(when) you take \(c.med)"
                : "\(c.s.name) tends to be worse \(when) you take \(c.med)"
            let detail = "\(c.s.name) averaged \(fmt(c.meanTaken))\(unit) \(when) you took every dose of \(c.med), and \(fmt(c.meanMissed))\(unit) otherwise (\(c.n) days)."
            out.append(Insight(id: c.id, kind: .association, title: title, detail: detail, sampleSize: c.n,
                               pValue: c.test.p, qValue: q[i], effectSize: c.test.effectSize,
                               strength: Insight.Strength(effect: c.test.effectSize), caveats: associationCaveats))
        }
        // Keep the strongest, at most one lag per medicine and measurement.
        var seen = Set<String>()
        return out.sorted { ($0.qValue ?? 1) < ($1.qValue ?? 1) }.filter { ins in
            let key = ins.id.split(separator: "|").dropLast().joined(separator: "|")
            return seen.insert(key).inserted
        }
    }

    static func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func fmt(_ v: Double) -> String { String(format: "%.1f", v) }
}
