import Foundation
import HealthKit

/// Read-only Apple Health access. Samples are summarised per day on the device for charts and
/// statistics; nothing read from Health is stored in Pillpack's database or uploaded.
@MainActor
final class HealthService {
    struct Metric: Identifiable, Hashable {
        let id: String
        let name: String
        let unitLabel: String
        let higherIsBetter: Bool
    }

    static let metrics: [Metric] = [
        Metric(id: "sleep", name: "Sleep", unitLabel: "h", higherIsBetter: true),
        Metric(id: "steps", name: "Steps", unitLabel: "steps", higherIsBetter: true),
        Metric(id: "resting_hr", name: "Resting heart rate", unitLabel: "bpm", higherIsBetter: false),
        Metric(id: "hrv", name: "Heart rate variability", unitLabel: "ms", higherIsBetter: true),
        Metric(id: "mindful", name: "Mindful minutes", unitLabel: "min", higherIsBetter: true),
    ]

    private let store = HKHealthStore()

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    private var readTypes: Set<HKObjectType> {
        var s = Set<HKObjectType>()
        if let t = HKObjectType.categoryType(forIdentifier: .sleepAnalysis) { s.insert(t) }
        if let t = HKObjectType.quantityType(forIdentifier: .stepCount) { s.insert(t) }
        if let t = HKObjectType.quantityType(forIdentifier: .restingHeartRate) { s.insert(t) }
        if let t = HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN) { s.insert(t) }
        if let t = HKObjectType.categoryType(forIdentifier: .mindfulSession) { s.insert(t) }
        return s
    }

    func requestAccess() async -> Bool {
        guard isAvailable else { return false }
        do {
            try await store.requestAuthorization(toShare: [], read: readTypes)
            return true
        } catch {
            return false
        }
    }

    /// Daily values for one metric over the last `days` days (local calendar days).
    func daily(_ metricID: String, days: Int, calendar: Calendar = .current) async -> [LocalDate: Double] {
        guard isAvailable else { return [:] }
        let end = Date()
        let start = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: end)) ?? end
        switch metricID {
        case "steps": return await quantity(.stepCount, unit: .count(), options: .cumulativeSum, start: start, end: end, calendar: calendar)
        case "resting_hr": return await quantity(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()), options: .discreteAverage, start: start, end: end, calendar: calendar)
        case "hrv": return await quantity(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli), options: .discreteAverage, start: start, end: end, calendar: calendar)
        case "sleep": return await category(.sleepAnalysis, start: start, end: end, calendar: calendar, asleepOnly: true).mapValues { $0 / 3600 }
        case "mindful": return await category(.mindfulSession, start: start, end: end, calendar: calendar, asleepOnly: false).mapValues { $0 / 60 }
        default: return [:]
        }
    }

    private func quantity(_ id: HKQuantityTypeIdentifier, unit: HKUnit, options: HKStatisticsOptions, start: Date, end: Date, calendar: Calendar) async -> [LocalDate: Double] {
        guard let type = HKQuantityType.quantityType(forIdentifier: id) else { return [:] }
        return await withCheckedContinuation { cont in
            let q = HKStatisticsCollectionQuery(quantityType: type, quantitySamplePredicate: HKQuery.predicateForSamples(withStart: start, end: end),
                                                options: options, anchorDate: calendar.startOfDay(for: start), intervalComponents: DateComponents(day: 1))
            q.initialResultsHandler = { _, results, _ in
                var out: [LocalDate: Double] = [:]
                results?.enumerateStatistics(from: start, to: end) { stats, _ in
                    let value = options.contains(.cumulativeSum) ? stats.sumQuantity()?.doubleValue(for: unit) : stats.averageQuantity()?.doubleValue(for: unit)
                    if let value { out[LocalDate(stats.startDate, calendar: calendar)] = value }
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }

    /// Total seconds per day of a category type. Sleep is attributed to the day the person woke up.
    private func category(_ id: HKCategoryTypeIdentifier, start: Date, end: Date, calendar: Calendar, asleepOnly: Bool) async -> [LocalDate: Double] {
        guard let type = HKCategoryType.categoryType(forIdentifier: id) else { return [:] }
        return await withCheckedContinuation { cont in
            let q = HKSampleQuery(sampleType: type, predicate: HKQuery.predicateForSamples(withStart: start, end: end), limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, _ in
                var out: [LocalDate: Double] = [:]
                for case let s as HKCategorySample in samples ?? [] {
                    if asleepOnly {
                        let asleep: Set<Int> = [HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue, HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                                                HKCategoryValueSleepAnalysis.asleepDeep.rawValue, HKCategoryValueSleepAnalysis.asleepREM.rawValue]
                        guard asleep.contains(s.value) else { continue }
                    }
                    out[LocalDate(s.endDate, calendar: calendar), default: 0] += s.endDate.timeIntervalSince(s.startDate)
                }
                cont.resume(returning: out)
            }
            store.execute(q)
        }
    }
}
