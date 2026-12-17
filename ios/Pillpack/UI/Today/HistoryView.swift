import SwiftUI

/// Searchable dose history. Corrections go through the repository, which keeps the inventory
/// ledger and adherence consistent (one record per slot, one ledger row per taken dose).
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var days = 30
    @State private var editing: Item?

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", taken = "Taken", missed = "Missed", skipped = "Skipped", asNeeded = "As needed"
        var id: String { rawValue }
    }

    struct Item: Identifiable, Hashable {
        let id: UUID
        let medicationID: UUID
        let name: String
        let when: Date
        let scheduledAt: Date?
        let state: String
        let takenAt: Date?
        let amount: Double?
        let note: String?
        let occurrence: DoseOccurrence?
        var hasRecord: Bool
    }

    var body: some View {
        let _ = model.dataVersion
        let items = load()
        List {
            Section {
                Picker("Show", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.menu)
                Picker("Period", selection: $days) {
                    Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90); Text("1 year").tag(365)
                }
                .pickerStyle(.menu)
            }
            .listRowBackground(Theme.card)
            if items.isEmpty {
                EmptyState(systemImage: "clock.arrow.circlepath", title: "Nothing here yet",
                           message: search.isEmpty ? "Doses you log will show up here." : "No doses match \u{201C}\(search)\u{201D}.")
                    .listRowBackground(Color.clear)
            }
            ForEach(grouped(items), id: \.0) { day, rows in
                Section(day.startDate(in: model.calendar).formatted(date: .abbreviated, time: .omitted)) {
                    ForEach(rows) { item in
                        Button { editing = item } label: { row(item) }
                            .listRowBackground(Theme.card)
                            .swipeActions {
                                if item.hasRecord {
                                    Button(role: .destructive) { remove(item) } label: { Label("Remove", systemImage: "arrow.uturn.backward") }
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .searchable(text: $search, prompt: "Search by medication")
        .navigationTitle("History")
        .sheet(item: $editing) { DoseEditSheet(item: $0) }
    }

    private func row(_ item: Item) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon(item.state)).font(.title3.weight(.bold)).foregroundStyle(color(item.state)).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.wb(.body, .semibold)).foregroundStyle(Theme.text)
                Text(detail(item)).font(.wb(.footnote)).foregroundStyle(Theme.muted)
                if let n = item.note { Text(n).font(.wb(.footnote)).foregroundStyle(Theme.muted).lineLimit(1) }
            }
            Spacer()
            Text(item.state).font(.wb(.footnote, .bold)).foregroundStyle(color(item.state))
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the record to correct it")
        .accessibilityIdentifier("history.\(item.name)")
    }

    private func detail(_ i: Item) -> String {
        var parts: [String] = []
        if let s = i.scheduledAt { parts.append("Due \(s.formatted(date: .omitted, time: .shortened))") } else { parts.append("As needed") }
        if let t = i.takenAt { parts.append("taken \(t.formatted(date: .omitted, time: .shortened))") }
        if let a = i.amount { parts.append(a.cleanString) }
        return parts.joined(separator: " · ")
    }

    private func icon(_ s: String) -> String {
        s.hasPrefix("Taken") ? "checkmark.circle.fill" : s == "Skipped" ? "forward.circle.fill" : s == "Missed" ? "exclamationmark.circle.fill" : "clock"
    }

    private func color(_ s: String) -> Color {
        s.hasPrefix("Taken") ? Theme.success : s == "Missed" ? Theme.danger : Theme.muted
    }

    private func load() -> [Item] {
        let names = Dictionary(uniqueKeysWithValues: model.repo.medications(includeArchived: true).map { ($0.id, $0.name) })
        var out: [Item] = []
        if filter != .asNeeded {
            for r in model.resolvedDoses(days: days) where r.state.isResolved {
                let ev = model.repo.doseEvent(r.id)
                out.append(Item(id: r.id, medicationID: r.occurrence.medicationID, name: names[r.occurrence.medicationID] ?? "Medication",
                                when: r.occurrence.scheduledAt, scheduledAt: r.occurrence.scheduledAt, state: r.state.label,
                                takenAt: ev?.takenAt, amount: ev?.amount, note: ev?.note, occurrence: r.occurrence,
                                hasRecord: ev != nil && ev?.deletedAt == nil))
            }
        }
        if filter == .all || filter == .asNeeded || filter == .taken {
            let since = Date().addingTimeInterval(-Double(days) * 86_400)
            for e in model.repo.liveDoseEvents() where e.scheduledFor == nil && (e.takenAt ?? e.loggedAt) >= since {
                out.append(Item(id: e.id, medicationID: e.medicationID, name: names[e.medicationID] ?? "Medication", when: e.takenAt ?? e.loggedAt,
                                scheduledAt: nil, state: "Taken", takenAt: e.takenAt, amount: e.amount, note: e.note, occurrence: nil, hasRecord: true))
            }
        }
        return out.filter { i in
            (search.isEmpty || i.name.localizedCaseInsensitiveContains(search)) && {
                switch filter {
                case .all, .asNeeded: return true
                case .taken: return i.state.hasPrefix("Taken")
                case .missed: return i.state == "Missed"
                case .skipped: return i.state == "Skipped"
                }
            }()
        }
        .sorted { $0.when > $1.when }
    }

    private func grouped(_ items: [Item]) -> [(LocalDate, [Item])] {
        Dictionary(grouping: items) { LocalDate($0.when, calendar: model.calendar) }.sorted { $0.key > $1.key }
    }

    private func remove(_ item: Item) {
        guard let ev = model.repo.doseEvent(item.id) else { return }
        model.repo.undo(ev)
        model.changed()
        model.show("Record removed", style: .info)
    }
}

/// Correct a dose: change status, time taken, amount or add a note.
struct DoseEditSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let item: HistoryView.Item
    @State private var status: DoseStatus = .taken
    @State private var takenAt = Date()
    @State private var amount: Double = 1
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(item.name).font(.wb(.headline, .bold))
                    if let s = item.scheduledAt { Text("Scheduled \(s.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary) }
                }
                Section("What happened") {
                    Picker("Status", selection: $status) {
                        Text("Taken").tag(DoseStatus.taken)
                        if item.scheduledAt != nil { Text("Skipped").tag(DoseStatus.skipped) }
                    }
                    .pickerStyle(.segmented)
                    if status == .taken {
                        DatePicker("Taken at", selection: $takenAt, in: ...Date())
                        Stepper("Amount: \(amount.cleanString)", value: $amount, in: 0.25...50, step: 0.25)
                    }
                    TextField("Note", text: $note, axis: .vertical)
                }
                Section {
                    Text("Changing a record updates your supply count and adherence automatically.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Correct record")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).accessibilityIdentifier("history.save") }
            }
            .onAppear {
                let ev = model.repo.doseEvent(item.id)
                status = ev?.status == .skipped ? .skipped : .taken
                takenAt = item.takenAt ?? item.scheduledAt ?? Date()
                amount = item.amount ?? item.occurrence?.amount ?? model.repo.medication(item.medicationID)?.doseAmount ?? 1
                note = item.note ?? ""
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        if let ev = model.repo.doseEvent(item.id), ev.deletedAt == nil {
            model.repo.edit(ev, status: status, takenAt: status == .taken ? takenAt : nil, amount: amount, note: note)
        } else if let med = model.repo.medication(item.medicationID) {
            let ev = model.repo.logDose(medication: med, slotID: item.id, scheduledFor: item.scheduledAt, status: status, at: takenAt, amount: amount, source: .app)
            if !note.isEmpty { model.repo.edit(ev, status: status, takenAt: takenAt, amount: amount, note: note) }
        }
        model.changed()
        model.show("Record updated")
        dismiss()
    }
}
