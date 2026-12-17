import Foundation

/// Supply forecast for one medication.
public struct SupplyForecast: Hashable, Sendable {
    public var onHand: Double
    /// Average amount used per day (from the schedule, or recent history for as-needed medicines).
    public var dailyUsage: Double
    public var daysRemaining: Double?
    public var runsOutOn: Date?
    /// Reorder by this date to keep `lowStockDays` of buffer.
    public var refillBy: Date?
    public var isLow: Bool
    public var isEmpty: Bool
}

public enum InventoryEngine {
    /// Stock on hand is always the sum of the ledger, so it can be recalculated from history at
    /// any time and corrections never drift.
    public static func onHand(_ ledger: [InventoryEntry], medicationID: UUID) -> Double {
        let total = ledger.lazy.filter { $0.medicationID == medicationID && !$0.isDeleted }.reduce(0) { $0 + $1.delta }
        return (total * 1000).rounded() / 1000
    }

    /// Average daily use of an as-needed medicine over the last `days` days of ledger history.
    public static func recentDailyUsage(_ ledger: [InventoryEntry], medicationID: UUID, now: Date, days: Int = 30) -> Double {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        let used = ledger.lazy
            .filter { $0.medicationID == medicationID && !$0.isDeleted && $0.kind == .dose && $0.occurredAt >= since && $0.occurredAt <= now }
            .reduce(0) { $0 - $1.delta }
        return max(0, used) / Double(days)
    }

    public static func forecast(for med: MedicationSpec, ledger: [InventoryEntry], now: Date, calendar: Calendar) -> SupplyForecast {
        let stock = onHand(ledger, medicationID: med.id)
        var usage = med.isScheduled ? ScheduleEngine.averageDailyAmount(for: med, from: now, calendar: calendar) : 0
        if usage == 0 { usage = recentDailyUsage(ledger, medicationID: med.id, now: now) }
        // A course that ends soon only needs enough to reach its end date.
        var days: Double?
        var runsOut: Date?
        var refillBy: Date?
        if usage > 0 {
            let d = max(0, stock) / usage
            days = d
            runsOut = now.addingTimeInterval(d * 86_400)
            refillBy = now.addingTimeInterval(max(0, d - Double(med.lowStockDays)) * 86_400)
            if let end = med.endDate {
                let endDate = end.adding(days: 1).startDate(in: calendar)
                if let r = runsOut, r > endDate { refillBy = nil }
            }
        }
        let isEmpty = stock <= 0
        let isLow: Bool = {
            if isEmpty { return true }
            guard let days else { return false }
            if refillBy == nil && med.endDate != nil { return false }
            return days <= Double(med.lowStockDays)
        }()
        return SupplyForecast(onHand: stock, dailyUsage: usage, daysRemaining: days, runsOutOn: runsOut, refillBy: refillBy, isLow: isLow, isEmpty: isEmpty)
    }

    /// How many doses the current stock covers at the usual dose amount.
    public static func dosesRemaining(onHand: Double, doseAmount: Double) -> Int {
        guard doseAmount > 0 else { return 0 }
        return Int((max(0, onHand) / doseAmount).rounded(.down))
    }

    /// The ledger change a dose record should produce. Taken doses take stock out; anything else
    /// (skipped, snoozed, deleted, un-taken) produces none, so correcting history keeps totals right.
    public static func ledgerDelta(for record: DoseRecord, defaultAmount: Double) -> Double? {
        guard !record.isDeleted, record.status == .taken else { return nil }
        return -(record.amount ?? defaultAmount)
    }

    /// The adjustment needed to make stock equal a counted value ("I have 24 left").
    public static func adjustment(toCount counted: Double, ledger: [InventoryEntry], medicationID: UUID) -> Double {
        counted - onHand(ledger, medicationID: medicationID)
    }
}
