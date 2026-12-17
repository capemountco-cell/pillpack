import AppIntents
import Foundation

/// "Hey Siri, what's my next dose in Pillpack?"
struct NextDoseIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Dose"
    static var description = IntentDescription("Tells you which medicine is due next.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        let now = Date()
        let meds = model.repo.medications()
        let start = model.calendar.startOfDay(for: now)
        let occ = ScheduleEngine.occurrences(for: meds.map(\.spec), from: start, to: now.addingTimeInterval(2 * 86_400), calendar: model.calendar)
        let resolved = AdherenceEngine.resolve(occ, records: model.repo.records(from: start, to: now.addingTimeInterval(2 * 86_400)), now: now, policy: model.settings.policy)
        let open = resolved.filter { r in
            switch r.state { case .due, .upcoming, .snoozed: return true; default: return false }
        }.sorted { $0.occurrence.scheduledAt < $1.occurrence.scheduledAt }
        guard let next = open.first, let med = model.repo.medication(next.occurrence.medicationID) else {
            return .result(dialog: "You're all caught up. Nothing else is scheduled soon.")
        }
        let name = model.settings.hideNamesInNotifications ? "a medicine" : med.name
        let when = next.occurrence.scheduledAt.formatted(date: .omitted, time: .shortened)
        if next.occurrence.scheduledAt <= now {
            return .result(dialog: "\(name) was due at \(when).")
        }
        return .result(dialog: "Next is \(name) at \(when).")
    }
}

/// "Log my doses in Pillpack": marks every dose that is due now as taken.
struct LogDueDosesIntent: AppIntent {
    static var title: LocalizedStringResource = "Log Due Doses"
    static var description = IntentDescription("Marks every dose that's due right now as taken.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        let now = Date()
        let start = model.calendar.startOfDay(for: now)
        let meds = model.repo.medications()
        let occ = ScheduleEngine.occurrences(for: meds.map(\.spec), from: start, to: now, calendar: model.calendar)
        let due = AdherenceEngine.resolve(occ, records: model.repo.records(from: start, to: now), now: now, policy: model.settings.policy)
            .filter { r in if case .due = r.state { return true }; if case .snoozed = r.state { return true }; return false }
        guard !due.isEmpty else { return .result(dialog: "Nothing is due right now.") }
        for r in due { model.log(r.occurrence, status: .taken, at: now, source: .siri) }
        return .result(dialog: due.count == 1 ? "Logged 1 dose as taken." : "Logged \(due.count) doses as taken.")
    }
}

struct PillpackShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextDoseIntent(), phrases: ["What's my next dose in \(.applicationName)", "Next dose in \(.applicationName)"],
                    shortTitle: "Next Dose", systemImageName: "pills")
        AppShortcut(intent: LogDueDosesIntent(), phrases: ["Log my doses in \(.applicationName)", "I took my meds in \(.applicationName)"],
                    shortTitle: "Log Due Doses", systemImageName: "checkmark.circle")
    }
}
