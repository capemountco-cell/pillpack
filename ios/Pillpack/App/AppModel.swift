import Foundation
import Observation
import SwiftData
import SwiftUI
import UserNotifications
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Preferences kept in UserDefaults (nothing sensitive).
@Observable
final class AppSettings {
    @ObservationIgnored private let d: UserDefaults

    var hasOnboarded: Bool { didSet { d.set(hasOnboarded, forKey: "hasOnboarded") } }
    var displayName: String { didSet { d.set(displayName, forKey: "displayName") } }
    var cloudSyncEnabled: Bool { didSet { d.set(cloudSyncEnabled, forKey: "cloudSyncEnabled") } }
    var hideNamesInNotifications: Bool { didSet { d.set(hideNamesInNotifications, forKey: "hideNames") } }
    var missedAfterHours: Double { didSet { d.set(missedAfterHours, forKey: "missedAfterHours") } }
    var healthKitEnabled: Bool { didSet { d.set(healthKitEnabled, forKey: "healthKitEnabled") } }
    var aiConsentVersion: String? { didSet { d.set(aiConsentVersion, forKey: "aiConsentVersion") } }
    var refillReminderHour: Int { didSet { d.set(refillReminderHour, forKey: "refillHour") } }

    static let aiPolicyVersion = "2026-12-ai-1"

    init(defaults: UserDefaults = .standard) {
        d = defaults
        hasOnboarded = defaults.bool(forKey: "hasOnboarded")
        displayName = defaults.string(forKey: "displayName") ?? ""
        cloudSyncEnabled = defaults.bool(forKey: "cloudSyncEnabled")
        hideNamesInNotifications = defaults.bool(forKey: "hideNames")
        missedAfterHours = defaults.object(forKey: "missedAfterHours") as? Double ?? 4
        healthKitEnabled = defaults.bool(forKey: "healthKitEnabled")
        aiConsentVersion = defaults.string(forKey: "aiConsentVersion")
        refillReminderHour = defaults.object(forKey: "refillHour") as? Int ?? 10
    }

    var policy: AdherencePolicy { AdherencePolicy(missedAfter: missedAfterHours * 3600, onTimeWindow: 3600) }
    var hasAIConsent: Bool { aiConsentVersion == Self.aiPolicyVersion }
}

struct Toast: Equatable, Identifiable {
    enum Style { case success, info, error }
    let id = UUID()
    let message: String
    var style: Style = .success
    var undo: (() -> Void)? = nil
    static func == (l: Toast, r: Toast) -> Bool { l.id == r.id }
}

/// Insights computed on the device for the Insights tab and reports.
struct InsightBundle {
    var days: Int
    var overall = AdherenceSummary()
    var daily: [LocalDate: AdherenceSummary] = [:]
    var byMedication: [UUID: AdherenceSummary] = [:]
    var byDayPart: [AdherenceEngine.DayPart: AdherenceSummary] = [:]
    var byWeekday: [Int: AdherenceSummary] = [:]
    var series: [DailySeries] = []
    var insights: [Insight] = []
    var streak = 0
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel(inMemory: ProcessInfo.processInfo.arguments.contains("-uitest"))

    let container: ModelContainer
    let repo: Repository
    let settings: AppSettings
    let client: SupabaseClient
    let sync: SyncService
    let drugs: DrugAPI
    @ObservationIgnored let notifications = NotificationService()
    @ObservationIgnored let health = HealthService()
    let isUITest: Bool

    var toast: Toast?
    var showAddMedication = false
    var showAddJournal = false
    var selectedTab: AppTab = .today
    /// Bumped after any change so non-@Query views can refresh.
    var dataVersion = 0
    var serverStatus: ServerStatus?

    init(inMemory: Bool) {
        isUITest = inMemory
        let c: ModelContainer
        do {
            c = try StoreFactory.makeContainer(inMemory: inMemory)
        } catch {
            // A broken store must never stop someone from seeing their reminders screen.
            c = try! StoreFactory.makeContainer(inMemory: true)
        }
        container = c
        repo = Repository(context: c.mainContext)
        settings = inMemory ? AppSettings(defaults: UserDefaults(suiteName: "pillpack.uitest") ?? .standard) : AppSettings()
        client = SupabaseClient()
        sync = SyncService(client: client, repo: repo)
        drugs = DrugAPI(client: client)
        if inMemory {
            UserDefaults(suiteName: "pillpack.uitest")?.removePersistentDomain(forName: "pillpack.uitest")
            settings.hasOnboarded = !ProcessInfo.processInfo.arguments.contains("-onboarding")
            settings.cloudSyncEnabled = false
            if ProcessInfo.processInfo.arguments.contains("-seed") { DemoData.seed(repo) }
        }
        sync.isEnabled = { [weak self] in self?.settings.cloudSyncEnabled == true && self?.isUITest == false }
        sync.onRemoteChanges = { [weak self] in self?.changed(sync: false) }
        notifications.registerCategories()
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.repo.calendar = .current
                self?.changed(sync: false)
            }
        }
    }

    var calendar: Calendar { repo.calendar }

    // MARK: Lifecycle

    func onForeground() {
        repo.calendar = .current
        for a in PendingDoseAction.drain() { apply(a, refresh: false) }
        changed(sync: true)
        Task { await sync.syncNow() }
        if serverStatus == nil, !isUITest {
            Task { serverStatus = try? await drugs.status() }
        }
    }

    /// After any data change: refresh reminders, widgets and schedule a sync.
    func changed(sync doSync: Bool = true) {
        dataVersion += 1
        writeWidgetSnapshot()
        Task { await rescheduleNotifications() }
        if doSync { sync.syncSoon() }
    }

    func show(_ message: String, style: Toast.Style = .success, undo: (() -> Void)? = nil) {
        toast = Toast(message: message, style: style, undo: undo)
    }

    // MARK: Doses

    func log(_ occurrence: DoseOccurrence, status: DoseStatus, at time: Date = Date(), source: DoseSource = .app) {
        guard let med = repo.medication(occurrence.medicationID) else { return }
        let event = repo.logDose(medication: med, slotID: occurrence.id, scheduledFor: occurrence.scheduledAt, status: status,
                                 at: time, amount: occurrence.amount, source: source)
        switch status {
        case .taken: Haptics.success()
        case .skipped, .missed: Haptics.warning()
        case .snoozed: Haptics.tap()
        }
        if source == .app {
            let verb = status == .taken ? "Taken" : status == .skipped ? "Skipped" : status == .snoozed ? "Snoozed" : "Marked missed"
            show("\(verb): \(med.name)") { [weak self] in self?.undo(event) }
        }
        Task { await notifications.clearDelivered(slots: [occurrence.id]) }
        changed()
    }

    func logAsNeeded(_ med: Medication, amount: Double, at time: Date = Date()) {
        let event = repo.logDose(medication: med, slotID: nil, scheduledFor: nil, status: .taken, at: time, amount: amount, source: .app)
        Haptics.success()
        show("Logged \(amount.cleanString) \(med.doseUnit) of \(med.name)") { [weak self] in self?.undo(event) }
        changed()
    }

    func undo(_ event: DoseEvent) {
        repo.undo(event)
        show("Undone", style: .info)
        changed()
    }

    func apply(_ action: PendingDoseAction, refresh: Bool = true) {
        guard let med = repo.medication(action.medicationID) else { return }
        let status: DoseStatus = action.action == "skipped" ? .skipped : .taken
        repo.logDose(medication: med, slotID: action.slotID, scheduledFor: action.scheduledAt, status: status,
                     at: action.at, amount: nil, source: .widget)
        if refresh { changed() }
    }

    func handleNotificationAction(_ actionID: String, userInfo: [AnyHashable: Any]) {
        let slots = Set((userInfo["slots"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
        guard !slots.isEmpty else { return }
        let now = Date()
        let meds = repo.medications()
        let occurrences = ScheduleEngine.occurrences(for: meds.map(\.spec), from: now.addingTimeInterval(-2 * 86_400), to: now.addingTimeInterval(86_400), calendar: calendar)
            .filter { slots.contains($0.id) }
        for o in occurrences {
            guard let med = repo.medication(o.medicationID) else { continue }
            switch actionID {
            case NotificationService.takeAction:
                repo.logDose(medication: med, slotID: o.id, scheduledFor: o.scheduledAt, status: .taken, at: now, amount: o.amount, source: .notification)
            case NotificationService.skipAction:
                repo.logDose(medication: med, slotID: o.id, scheduledFor: o.scheduledAt, status: .skipped, at: now, amount: o.amount, source: .notification)
            case NotificationService.snoozeAction:
                repo.logDose(medication: med, slotID: o.id, scheduledFor: o.scheduledAt, status: .snoozed, at: now, amount: o.amount, source: .notification)
            default:
                break
            }
        }
        if actionID == UNNotificationDefaultActionIdentifier { selectedTab = .today }
        changed()
    }

    // MARK: Reminders and widgets

    func rescheduleNotifications() async {
        guard !isUITest else { return }
        let meds = repo.medications()
        let now = Date()
        let records = repo.records(from: now.addingTimeInterval(-86_400), to: now.addingTimeInterval(8 * 86_400))
        var forecasts: [UUID: SupplyForecast] = [:]
        for m in meds where m.inventoryEnabled { forecasts[m.id] = repo.forecast(m, now: now) }
        let plan = NotificationPlanner.plan(medications: meds.map(\.spec), records: records, forecasts: forecasts, now: now, calendar: calendar,
                                            prefs: NotificationPrefs(hideNames: settings.hideNamesInNotifications, refillHour: settings.refillReminderHour))
        await notifications.apply(plan)
    }

    func writeWidgetSnapshot() {
        let now = Date()
        let meds = repo.medications()
        let byID = Dictionary(uniqueKeysWithValues: meds.map { ($0.id, $0) })
        let start = calendar.startOfDay(for: now)
        let end = start.addingTimeInterval(2 * 86_400)
        let occ = ScheduleEngine.occurrences(for: meds.map(\.spec), from: start, to: end, calendar: calendar)
        let resolved = AdherenceEngine.resolve(occ, records: repo.records(from: start, to: end), now: now, policy: settings.policy)
        let doses: [WidgetSnapshot.Dose] = resolved.compactMap { r in
            guard let m = byID[r.occurrence.medicationID] else { return nil }
            let status: String
            switch r.state {
            case .taken: status = "taken"
            case .skipped: status = "skipped"
            case .missed: status = "missed"
            default: status = "pending"
            }
            return WidgetSnapshot.Dose(id: r.id, medicationID: m.id, name: m.name,
                                       detail: [m.strengthText, "\(r.occurrence.amount.cleanString) \(m.doseUnit)"].filter { !$0.isEmpty }.joined(separator: " · "),
                                       scheduledAt: r.occurrence.scheduledAt, status: status, colorHex: m.colorHex, form: m.formRaw, shape: m.shapeRaw)
        }
        let low = meds.filter { $0.inventoryEnabled && repo.forecast($0, now: now).isLow }.map(\.name)
        let snap = WidgetSnapshot(generatedAt: now, doses: doses, lowStockNames: low, hideNames: settings.hideNamesInNotifications)
        snap.save()
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    // MARK: Analytics

    func resolvedDoses(days: Int, now: Date = Date()) -> [ResolvedDose] {
        let end = now
        let start = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
        let meds = repo.medications(includeArchived: true)
        let occ = ScheduleEngine.occurrences(for: meds.map { m -> MedicationSpec in var s = m.spec; s.isArchived = false; return s },
                                             from: start, to: end, calendar: calendar)
        // Archived medicines only count up to the day they were stopped.
        let stopped = Dictionary(uniqueKeysWithValues: meds.compactMap { m in m.archivedAt.map { (m.id, $0) } })
        let relevant = occ.filter { o in stopped[o.medicationID].map { o.scheduledAt < $0 } ?? true }
        return AdherenceEngine.resolve(relevant, records: repo.records(from: start, to: end), now: now, policy: settings.policy)
    }

    func computeInsights(days: Int) async -> InsightBundle {
        var b = InsightBundle(days: days)
        let resolved = resolvedDoses(days: days)
        b.overall = AdherenceEngine.summarize(resolved)
        b.daily = AdherenceEngine.byDay(resolved)
        b.byMedication = AdherenceEngine.byMedication(resolved)
        b.byDayPart = AdherenceEngine.byDayPart(resolved)
        b.byWeekday = AdherenceEngine.byWeekday(resolved)
        b.streak = AdherenceEngine.currentStreak(byDay: b.daily, today: LocalDate(Date(), calendar: calendar))

        // Per-medication "took every scheduled dose that day".
        var taken: [UUID: [LocalDate: Bool]] = [:]
        for (medID, group) in Dictionary(grouping: resolved, by: { $0.occurrence.medicationID }) {
            for (day, doses) in Dictionary(grouping: group, by: { $0.occurrence.day }) {
                let resolvedDoses = doses.filter { $0.state.isResolved }
                guard resolvedDoses.count == doses.count, !doses.isEmpty else { continue }
                taken[medID, default: [:]][day] = doses.allSatisfy { if case .taken = $0.state { return true } else { return false } }
            }
        }

        b.series = journalSeries(days: days)
        if settings.healthKitEnabled && !isUITest {
            for m in HealthService.metrics {
                let v = await health.daily(m.id, days: days, calendar: calendar)
                if !v.isEmpty { b.series.append(DailySeries(key: "hk.\(m.id)", name: m.name, higherIsBetter: m.higherIsBetter, unit: m.unitLabel, values: v)) }
            }
        }
        let names = Dictionary(uniqueKeysWithValues: repo.medications(includeArchived: true).map { ($0.id, $0.name) })
        b.insights = InsightEngine.insights(dailyAdherence: b.daily, taken: taken, medicationNames: names, series: b.series, dayParts: b.byDayPart)
        return b
    }

    /// Daily averages of journal scales and symptom severities.
    func journalSeries(days: Int) -> [DailySeries] {
        let since = calendar.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let entries = repo.journalEntries().filter { $0.recordedAt >= since }
        func avg(_ key: String, _ name: String, better: Bool, unit: String = "", _ value: (JournalEntry) -> Int?) -> DailySeries? {
            var sums: [LocalDate: (Double, Int)] = [:]
            for e in entries { if let v = value(e) { let d = LocalDate(e.recordedAt, calendar: calendar); let s = sums[d] ?? (0, 0); sums[d] = (s.0 + Double(v), s.1 + 1) } }
            guard !sums.isEmpty else { return nil }
            return DailySeries(key: key, name: name, higherIsBetter: better, unit: unit, values: sums.mapValues { $0.0 / Double($0.1) })
        }
        var out = [
            avg("mood", "Mood", better: true) { $0.mood },
            avg("energy", "Energy", better: true) { $0.energy },
            avg("sleep_quality", "Sleep quality", better: true) { $0.sleepQuality },
            avg("stress", "Stress", better: false) { $0.stress },
            avg("pain", "Pain", better: false) { $0.pain },
            avg("headache", "Headache", better: false) { $0.headache },
        ].compactMap { $0 }
        let symptoms = repo.symptoms().filter { $0.recordedAt >= since }
        for (name, group) in Dictionary(grouping: symptoms, by: { $0.name.lowercased() }) where group.count >= 3 {
            var byDay: [LocalDate: Double] = [:]
            for s in group { let d = LocalDate(s.recordedAt, calendar: calendar); byDay[d] = max(byDay[d] ?? 0, Double(s.severity)) }
            out.append(DailySeries(key: "symptom.\(name)", name: group[0].name.capitalized, higherIsBetter: false, unit: "/10", values: byDay))
        }
        return out
    }

    /// Aggregated numbers only (no names of notes, no free text) for the optional AI summary.
    func aiStats(_ b: InsightBundle) -> [String: Any] {
        let names = Dictionary(uniqueKeysWithValues: repo.medications(includeArchived: true).map { ($0.id, $0.name) })
        var byMed: [[String: Any]] = []
        for (id, sum) in b.byMedication {
            guard let name = names[id] else { continue }
            byMed.append(["medication": name, "rate": nz(sum.rate), "resolved": sum.resolved])
        }
        var byPart: [[String: Any]] = []
        for (part, sum) in b.byDayPart {
            byPart.append(["part": part.rawValue, "rate": nz(sum.rate), "resolved": sum.resolved])
        }
        var averages: [[String: Any]] = []
        for series in b.series {
            let vals = Array(series.values.values)
            averages.append(["measure": series.name, "mean": nz(Stats.mean(vals)), "days": vals.count])
        }
        var findings: [[String: Any]] = []
        for i in b.insights {
            findings.append(["title": i.title, "kind": i.kind.rawValue, "days": i.sampleSize, "p_adjusted": nz(i.qValue), "effect": nz(i.effectSize)])
        }
        var out: [String: Any] = [:]
        out["period_days"] = b.days
        out["adherence_rate"] = nz(b.overall.rate)
        out["on_time_rate"] = nz(b.overall.onTimeRate)
        out["doses_taken"] = b.overall.taken
        out["doses_missed"] = b.overall.missed
        out["doses_skipped"] = b.overall.skipped
        out["streak_days"] = b.streak
        out["by_medication"] = byMed
        out["by_time_of_day"] = byPart
        out["averages"] = averages
        out["findings"] = findings
        return out
    }

    // MARK: Reports and export

    func buildReport(_ options: ReportOptions) async -> ReportData {
        let b = await computeInsights(days: options.days)
        let to = Date()
        let from = calendar.date(byAdding: .day, value: -options.days, to: calendar.startOfDay(for: to)) ?? to
        let meds = repo.medications()
        let medRows = meds.map { m -> ReportData.MedRow in
            let s = b.byMedication[m.id]
            let stock: String
            if m.inventoryEnabled {
                let f = repo.forecast(m)
                stock = "\(f.onHand.cleanString) left" + (f.daysRemaining.map { " (~\(Int($0)) days)" } ?? "")
            } else { stock = "—" }
            return .init(name: [m.name, m.strengthText].filter { !$0.isEmpty }.joined(separator: " "), dose: m.doseText,
                         schedule: m.isPRN ? "As needed" : m.schedule.summary(using: { Self.timeString($0) }),
                         adherence: s?.rate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—", stock: stock, notes: m.notes)
        }
        let names = Dictionary(uniqueKeysWithValues: repo.medications(includeArchived: true).map { ($0.id, $0.name) })
        let doseLog = resolvedDoses(days: options.days).filter { $0.state.isResolved }.map {
            ReportData.DoseRow(when: $0.occurrence.scheduledAt, name: names[$0.occurrence.medicationID] ?? "Medication", status: $0.state.label)
        }
        let entries = repo.journalEntries().filter { $0.recordedAt >= from }
        let moods = entries.compactMap(\.mood).map(Double.init)
        let energies = entries.compactMap(\.energy).map(Double.init)
        let symptoms = Dictionary(grouping: repo.symptoms().filter { $0.recordedAt >= from }, by: { $0.name.capitalized })
            .map { ReportData.SymptomRow(name: $0.key, count: $0.value.count, averageSeverity: Stats.mean($0.value.map { Double($0.severity) }) ?? 0) }
            .sorted { $0.count > $1.count }
        let changes = meds.flatMap { repo.changes(for: $0.id) }.filter { $0.changedAt >= from }.sorted { $0.changedAt > $1.changedAt }.map { ($0.changedAt, $0.summary) }
        let daily = b.daily.sorted { $0.key < $1.key }.compactMap { d, s in s.rate.map { (d, $0) } }
        return ReportData(options: options, from: from, to: to, medications: medRows, overall: b.overall, daily: daily, doseLog: doseLog,
                          moodAverage: Stats.mean(moods), energyAverage: Stats.mean(energies), symptoms: symptoms,
                          journalNotes: entries.compactMap { e in e.note.map { (e.recordedAt, $0) } }, insights: b.insights, changes: changes)
    }

    /// A CSV of every dose record on this device, for spreadsheets.
    func exportDosesCSV() -> URL {
        let names = Dictionary(uniqueKeysWithValues: repo.all(Medication.self).map { ($0.id, $0.name) })
        var w = CSVWriter(header: ["medication", "scheduled_for", "status", "taken_at", "amount", "source", "note"])
        for e in repo.liveDoseEvents().sorted(by: { ($0.scheduledFor ?? $0.loggedAt) < ($1.scheduledFor ?? $1.loggedAt) }) {
            w.append([names[e.medicationID] ?? "", e.scheduledFor.map(PostgresDate.format), e.statusRaw, e.takenAt.map(PostgresDate.format),
                      e.amount?.cleanString, e.sourceRaw, e.note])
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pillpack-doses.csv")
        try? Data(w.text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// A full JSON export of everything on this device (portable, human-readable).
    func exportAllJSON() -> URL {
        var out: [String: JSONValue] = ["format": .string("pillpack-local-export-v1"), "exported_at": .from(Date())]
        func add<T: SyncApplicable>(_ t: T.Type) {
            var rows: [JSONValue] = []
            for r in repo.all(t) where r.deletedAt == nil {
                for (_, rs) in r.rows() { rows += rs.map { JSONValue.object($0) } }
            }
            out[T.table.rawValue] = .array(rows)
        }
        add(Medication.self); add(DoseEvent.self); add(InventoryTransaction.self); add(Refill.self); add(MedicationChange.self)
        add(JournalEntry.self); add(Symptom.self); add(HealthObservation.self); add(GeneratedInsight.self); add(Consent.self)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pillpack-export.json")
        try? (try? enc.encode(JSONValue.object(out)))?.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// Deletes cloud data (and optionally the login), then everything on this device.
    func deleteEverything(deleteCloud: Bool, deleteLogin: Bool) async throws {
        if deleteCloud && client.isSignedIn {
            try await drugs.deleteCloudData(deleteLogin: deleteLogin)
        }
        repo.eraseAll()
        notifications.removeAll()
        sync.resetCursor()
        if deleteCloud { await client.signOut() }
        WidgetSnapshot.empty.save()
        settings.cloudSyncEnabled = false
        changed(sync: false)
    }

    private func nz(_ v: Double?) -> Any { v.map { $0 as Any } ?? NSNull() }

    nonisolated static func timeString(_ t: DoseTime) -> String {
        let d = Calendar.current.date(from: DateComponents(hour: t.hour, minute: t.minute)) ?? Date()
        return d.formatted(date: .omitted, time: .shortened)
    }
}

enum AppTab: Hashable {
    case today, medications, journal, insights, profile
}
