import SwiftData
import SwiftUI

struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Query(sort: \Medication.name) private var allMeds: [Medication]
    @Query private var events: [DoseEvent]
    @State private var showHistory = false
    @State private var retime: ResolvedDose?

    private var meds: [Medication] { allMeds.filter { $0.deletedAt == nil && $0.archivedAt == nil } }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                content(now: context.date)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationDestination(isPresented: $showHistory) { HistoryView() }
            .sheet(item: $retime) { dose in RetimeSheet(dose: dose) }
        }
    }

    private func content(now: Date) -> some View {
        let cal = model.calendar
        let specs = meds.map(\.spec)
        let occ = ScheduleEngine.occurrences(for: specs, onDayOf: now, calendar: cal)
        let start = cal.startOfDay(for: now)
        let records = events.filter { $0.deletedAt == nil }.map(\.record)
        let resolved = AdherenceEngine.resolve(occ, records: records, now: now, policy: model.settings.policy)
        let summary = AdherenceEngine.summarize(resolved)
        let byID = Dictionary(uniqueKeysWithValues: meds.map { ($0.id, $0) })
        let prnMeds = meds.filter(\.isPRN)
        let prnToday = events.filter { $0.deletedAt == nil && $0.scheduledFor == nil && $0.status == .taken && ($0.takenAt ?? $0.loggedAt) >= start }
        _ = model.dataVersion

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(now: now)
                banners
                if meds.isEmpty {
                    WBCard {
                        EmptyState(systemImage: "pills.fill", title: "Let's add your first medication",
                                   message: "Search by name, scan the barcode on the box, or read your pharmacy label. You'll confirm every detail before it's saved.",
                                   tint: Theme.pink, actionTitle: "Add medication") { model.showAddMedication = true }
                    }
                } else {
                    ProgressCard(summary: summary, total: resolved.count, now: now)
                    if resolved.isEmpty {
                        WBCard {
                            EmptyState(systemImage: "sun.max.fill", title: "Nothing scheduled today",
                                       message: prnMeds.isEmpty ? "Enjoy your day." : "As-needed medicines are below if you need them.", tint: Theme.sun)
                        }
                    }
                    ForEach(AdherenceEngine.DayPart.allCases.sortedForDay, id: \.self) { part in
                        let doses = resolved.filter { AdherenceEngine.DayPart(minutes: $0.occurrence.time.minutesFromMidnight) == part }
                        let takenCount = doses.filter(\.state.isTaken).count
                        if !doses.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                SectionHeader(title: part.displayName, trailing: "\(takenCount)/\(doses.count)")
                                ForEach(doses) { dose in
                                    if let med = byID[dose.occurrence.medicationID] {
                                        DoseRow(dose: dose, medication: med, onRetime: { retime = dose })
                                    }
                                }
                            }
                        }
                    }
                    if !prnMeds.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "As needed", trailing: prnToday.isEmpty ? nil : "\(prnToday.count) today")
                            ForEach(prnMeds) { med in
                                PRNRow(medication: med, todayCount: prnToday.filter { $0.medicationID == med.id }.count,
                                       last: prnToday.filter { $0.medicationID == med.id }.compactMap(\.takenAt).max())
                            }
                        }
                    }
                }
                Spacer(minLength: 100)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .readableWidth()
        }
        .refreshable { await model.sync.syncNow() }
    }

    private func header(now: Date) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.wb(.subheadline, .semibold)).foregroundStyle(Theme.muted)
                Text(greeting(now)).font(.wb(.largeTitle, .heavy)).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
            IconTileButton(systemImage: "clock.arrow.circlepath", label: "History", tint: Theme.sky) { showHistory = true }
                .accessibilityIdentifier("today.history")
        }
    }

    private func greeting(_ now: Date) -> String {
        let h = model.calendar.component(.hour, from: now)
        let name = model.settings.displayName.isEmpty ? "" : ", \(model.settings.displayName)"
        switch h {
        case 5..<12: return "Good morning\(name)"
        case 12..<17: return "Good afternoon\(name)"
        case 17..<22: return "Good evening\(name)"
        default: return "Hello\(name)"
        }
    }

    @ViewBuilder private var banners: some View {
        let low = meds.filter { $0.inventoryEnabled && model.repo.forecast($0).isLow }
        if case .failed(let message) = model.sync.state {
            StatusBanner(kind: .warning, text: message, actionTitle: "Retry") { Task { await model.sync.syncNow() } }
        } else if model.sync.state == .offline && model.settings.cloudSyncEnabled {
            StatusBanner(kind: .offline, text: "Offline. Everything you log is saved and will sync later.")
        }
        if model.notifications.authorization == .denied && !meds.isEmpty {
            StatusBanner(kind: .warning, text: "Notifications are off, so reminders can't appear.", actionTitle: "Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        }
        ForEach(low) { med in
            StatusBanner(kind: .warning, text: lowText(med), actionTitle: "Refill") {
                model.selectedTab = .medications
            }
        }
    }

    private func lowText(_ med: Medication) -> String {
        let f = model.repo.forecast(med)
        if f.isEmpty { return "\(med.name) may have run out." }
        if let d = f.daysRemaining { return "\(med.name) is running low: about \(max(0, Int(d))) days left." }
        return "\(med.name) is running low."
    }
}

extension SlotState {
    var isTaken: Bool { if case .taken = self { return true } else { return false } }
}

private extension Array where Element == AdherenceEngine.DayPart {
    var sortedForDay: [AdherenceEngine.DayPart] { [.morning, .afternoon, .evening, .night].filter { contains($0) } }
}

// MARK: - Progress

private struct ProgressCard: View {
    let summary: AdherenceSummary
    let total: Int
    let now: Date
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let done = summary.taken + summary.skipped
        let fraction = total == 0 ? 0 : Double(summary.taken) / Double(total)
        WBCard(tint: Theme.mint.fill) {
            HStack(spacing: 18) {
                ZStack {
                    Circle().stroke(Theme.card.opacity(0.7), lineWidth: 12)
                    Circle().trim(from: 0, to: fraction)
                        .stroke(Theme.success, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .spring(response: 0.5), value: fraction)
                    Text("\(summary.taken)/\(total)").font(.wb(.title3, .heavy)).foregroundStyle(Theme.mint.ink)
                }
                .frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: 4) {
                    Text(message(done: done)).font(.wb(.headline, .bold)).foregroundStyle(Theme.mint.ink)
                    Text(detail).font(.wb(.subheadline)).foregroundStyle(Theme.mint.ink.opacity(0.85))
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(summary.taken) of \(total) doses taken today. \(message(done: done))")
    }

    private func message(done: Int) -> String {
        if total == 0 { return "A quiet day" }
        if done == total { return summary.taken == total ? "All done for today" : "Everything's logged" }
        if summary.taken == 0 && summary.missed == 0 { return "Ready when you are" }
        return "Nice, keep going"
    }

    private var detail: String {
        var parts: [String] = []
        if summary.pending > 0 { parts.append("\(summary.pending) to go") }
        if summary.skipped > 0 { parts.append("\(summary.skipped) skipped") }
        if summary.missed > 0 { parts.append("\(summary.missed) missed") }
        return parts.isEmpty ? "One step at a time." : parts.joined(separator: " · ")
    }
}

// MARK: - Dose row

struct DoseRow: View {
    @Environment(AppModel.self) private var model
    let dose: ResolvedDose
    let medication: Medication
    var onRetime: () -> Void = {}

    var body: some View {
        let t = dose.occurrence.scheduledAt.formatted(date: .omitted, time: .shortened)
        WBCard(padding: 12, tint: isDone ? Theme.sunken : nil) {
            HStack(spacing: 12) {
                PillView(form: medication.form, shape: medication.shape, colorHex: medication.colorHex, secondaryHex: medication.secondaryColorHex, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(medication.name).font(.wb(.headline, .bold)).foregroundStyle(Theme.text)
                        .strikethrough(isDone && !isTaken, color: Theme.muted)
                    Text(detailLine).font(.wb(.subheadline)).foregroundStyle(Theme.muted).lineLimit(2)
                    HStack(spacing: 6) {
                        Tag(text: t, tint: Theme.sand, systemImage: "clock")
                        stateTag
                        if let food = medication.food.shortLabel { Tag(text: food, tint: Theme.sun, systemImage: "fork.knife") }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(medication.name), \(detailLine), \(t), \(dose.state.label)")
                .accessibilityIdentifier("dose.\(medication.name)")
                .accessibilityActions {
                    Button("Mark taken") { model.log(dose.occurrence, status: .taken) }
                    Button("Skip") { model.log(dose.occurrence, status: .skipped) }
                    Button("Snooze") { model.log(dose.occurrence, status: .snoozed) }
                }
                Spacer(minLength: 4)
                actionButton
            }
        }
        .contentShape(Rectangle())
        .contextMenu { menu }
        .swipeActions(edge: .leading) {
            Button { model.log(dose.occurrence, status: .taken) } label: { Label("Taken", systemImage: "checkmark") }.tint(Theme.success)
        }
        .swipeActions(edge: .trailing) {
            Button { model.log(dose.occurrence, status: .skipped) } label: { Label("Skip", systemImage: "forward") }.tint(.gray)
        }
        .accessibilityElement(children: .contain)
    }

    private var isTaken: Bool { dose.state.isTaken }
    private var isDone: Bool { dose.state.isResolved }

    private var detailLine: String {
        let amount = "\(dose.occurrence.amount.cleanString) \(NotificationPlanner.unit(medication.doseUnit, dose.occurrence.amount))"
        return [medication.strengthText, amount].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    @ViewBuilder private var stateTag: some View {
        switch dose.state {
        case .taken(let at, let onTime):
            Tag(text: onTime ? "Taken \(at.formatted(date: .omitted, time: .shortened))" : "Late \(at.formatted(date: .omitted, time: .shortened))",
                tint: Theme.mint, systemImage: "checkmark")
        case .skipped: Tag(text: "Skipped", tint: Theme.sand)
        case .missed: Tag(text: "Missed", tint: Theme.pink)
        case .snoozed(let until): Tag(text: "Until \(until.formatted(date: .omitted, time: .shortened))", tint: Theme.grape, systemImage: "zzz")
        case .due: Tag(text: "Due", tint: Theme.pink, systemImage: "bell.fill")
        case .upcoming: EmptyView()
        }
    }

    @ViewBuilder private var actionButton: some View {
        if isTaken {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 34)).foregroundStyle(Theme.success)
                .frame(width: 48, height: 48).accessibilityHidden(true)
        } else {
            Button { model.log(dose.occurrence, status: .taken) } label: {
                Image(systemName: "checkmark").font(.system(size: 20, weight: .heavy))
            }
            .buttonStyle(ChunkyButtonStyle(face: Theme.success, edge: Theme.successEdge, radius: 16, depth: 4, fullWidth: false, height: 48))
            .frame(width: 60)
            .accessibilityLabel("Mark \(medication.name) taken")
            .accessibilityIdentifier("take.\(medication.name)")
        }
    }

    @ViewBuilder private var menu: some View {
        Button { model.log(dose.occurrence, status: .taken) } label: { Label("Taken now", systemImage: "checkmark.circle") }
        Button { onRetime() } label: { Label("Taken at another time…", systemImage: "clock") }
        Menu {
            ForEach([10, 30, 60], id: \.self) { m in
                Button("\(m) minutes") {
                    if let med = model.repo.medication(dose.occurrence.medicationID) {
                        model.repo.logDose(medication: med, slotID: dose.occurrence.id, scheduledFor: dose.occurrence.scheduledAt,
                                           status: .snoozed, amount: dose.occurrence.amount, snoozeMinutes: m)
                        model.show("Snoozed \(m) minutes", style: .info)
                        model.changed()
                    }
                }
            }
        } label: { Label("Snooze", systemImage: "zzz") }
        Button { model.log(dose.occurrence, status: .skipped) } label: { Label("Skip", systemImage: "forward") }
        if let event = model.repo.doseEvent(dose.occurrence.id), event.deletedAt == nil {
            Button(role: .destructive) { model.undo(event) } label: { Label("Clear this entry", systemImage: "arrow.uturn.backward") }
        }
    }
}

/// "I took it at 7:40": logs a dose at a chosen time.
struct RetimeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let dose: ResolvedDose
    @State private var time = Date()

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                DatePicker("Taken at", selection: $time, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                Button("Save") {
                    model.log(dose.occurrence, status: .taken, at: time)
                    dismiss()
                }
                .buttonStyle(ChunkyButtonStyle.success)
                Spacer()
            }
            .padding(20)
            .navigationTitle("When did you take it?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear { time = min(Date(), dose.occurrence.scheduledAt) }
        }
        .presentationDetents([.large])
    }
}

// MARK: - As needed

private struct PRNRow: View {
    @Environment(AppModel.self) private var model
    let medication: Medication
    let todayCount: Int
    let last: Date?

    var body: some View {
        WBCard(padding: 12) {
            HStack(spacing: 12) {
                PillView(form: medication.form, shape: medication.shape, colorHex: medication.colorHex, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(medication.name).font(.wb(.headline, .bold)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.wb(.subheadline)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button("Log") { model.logAsNeeded(medication, amount: medication.doseAmount) }
                    .buttonStyle(ChunkyButtonStyle(face: Theme.sun.ink, edge: Theme.sun.ink.blended(with: .black, amount: 0.3), radius: 16, depth: 4, fullWidth: false, height: 48))
                    .accessibilityLabel("Log a dose of \(medication.name)")
            }
        }
    }

    private var subtitle: String {
        var s = [medication.strengthText, medication.doseText].filter { !$0.isEmpty }.joined(separator: " · ")
        if let last { s += " · last \(last.formatted(date: .omitted, time: .shortened))" }
        if todayCount > 0 { s += " · \(todayCount)× today" }
        return s
    }
}

struct PRNLogSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Medication.name) private var meds: [Medication]
    @State private var selected: UUID?
    @State private var amount: Double = 1
    @State private var time = Date()

    private var prn: [Medication] { meds.filter { $0.isPRN && $0.deletedAt == nil && $0.archivedAt == nil } }

    var body: some View {
        NavigationStack {
            Form {
                if prn.isEmpty {
                    EmptyState(systemImage: "hand.tap.fill", title: "No as-needed medicines yet",
                               message: "When you add a medication, choose \"As needed\" as its schedule.", tint: Theme.sun)
                } else {
                    Picker("Medicine", selection: $selected) {
                        ForEach(prn) { m in Text(m.name).tag(Optional(m.id)) }
                    }
                    Stepper("Amount: \(amount.cleanString)", value: $amount, in: 0.5...20, step: 0.5)
                    DatePicker("Time", selection: $time, in: ...Date())
                }
            }
            .navigationTitle("Log a dose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log") {
                        if let id = selected, let med = model.repo.medication(id) {
                            model.logAsNeeded(med, amount: amount, at: time)
                            dismiss()
                        }
                    }
                    .disabled(selected == nil)
                }
            }
            .onAppear {
                if selected == nil, let first = prn.first { selected = first.id; amount = first.doseAmount }
            }
            .onChange(of: selected) { _, id in
                if let id, let m = model.repo.medication(id) { amount = m.doseAmount }
            }
        }
    }
}
