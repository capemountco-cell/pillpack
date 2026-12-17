import SwiftData
import SwiftUI

struct JournalView: View {
    @Environment(AppModel.self) private var model
    @Query(sort: \JournalEntry.recordedAt, order: .reverse) private var entries: [JournalEntry]
    @State private var search = ""
    @State private var editing: JournalEntry?

    private var live: [JournalEntry] {
        entries.filter { e in
            e.deletedAt == nil && (search.isEmpty
                || (e.note ?? "").localizedCaseInsensitiveContains(search)
                || e.tags.contains { $0.localizedCaseInsensitiveContains(search) }
                || model.repo.symptoms(entryID: e.id).contains { $0.name.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        let _ = model.dataVersion
        NavigationStack {
            List {
                if entries.allSatisfy({ $0.deletedAt != nil }) {
                    EmptyState(systemImage: "book.closed.fill", title: "Your journal is empty",
                               message: "A quick check-in takes ten seconds. Over time it shows how you feel alongside your medicines.",
                               tint: Theme.grape, actionTitle: "Check in now") { model.showAddJournal = true }
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(groupedDays, id: \.0) { day, items in
                        Section(day.startDate(in: model.calendar).formatted(date: .complete, time: .omitted)) {
                            ForEach(items) { e in
                                Button { editing = e } label: { JournalRow(entry: e) }
                                    .listRowBackground(Theme.card)
                                    .swipeActions {
                                        Button(role: .destructive) { delete(e) } label: { Label("Delete", systemImage: "trash") }
                                    }
                                    .contextMenu {
                                        Button { editing = e } label: { Label("Edit", systemImage: "pencil") }
                                        Button(role: .destructive) { delete(e) } label: { Label("Delete", systemImage: "trash") }
                                    }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .searchable(text: $search, prompt: "Search notes, tags, symptoms")
            .navigationTitle("Journal")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.showAddJournal = true } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New check-in")
                }
            }
            .sheet(item: $editing) { JournalEditor(entry: $0) }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 70) }
        }
    }

    private var groupedDays: [(LocalDate, [JournalEntry])] {
        Dictionary(grouping: live) { LocalDate($0.recordedAt, calendar: model.calendar) }
            .sorted { $0.key > $1.key }
    }

    private func delete(_ e: JournalEntry) {
        model.repo.deleteJournal(e)
        model.changed()
        model.show("Entry deleted", style: .info)
    }
}

private struct JournalRow: View {
    @Environment(AppModel.self) private var model
    let entry: JournalEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(entry.recordedAt.formatted(date: .omitted, time: .shortened)).font(.wb(.subheadline, .bold)).foregroundStyle(Theme.muted)
                if let m = entry.mood { Text(JournalScale.mood.emoji(m)).accessibilityLabel("Mood \(m) of 5") }
                Spacer()
            }
            let scales = JournalScale.all.compactMap { s in s.value(entry).map { "\(s.name) \($0)/\(s.max)" } }
            if !scales.isEmpty { Text(scales.joined(separator: " · ")).font(.wb(.footnote)).foregroundStyle(Theme.muted) }
            let symptoms = model.repo.symptoms(entryID: entry.id)
            if !symptoms.isEmpty {
                TagRow(items: symptoms.map { "\($0.name) \($0.severity)/10" }, tint: Theme.pink)
            }
            if let n = entry.note { Text(n).font(.wb(.body)).foregroundStyle(Theme.text).lineLimit(3) }
            if !entry.tags.isEmpty { TagRow(items: entry.tags.map { "#\($0)" }, tint: Theme.sky) }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// A row of read-only tags that wraps to the next line when needed.
struct TagRow: View {
    let items: [String]
    var tint: Theme.Tint = Theme.sand
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { ForEach(items, id: \.self) { Tag(text: $0, tint: tint) } }
            VStack(alignment: .leading, spacing: 6) { ForEach(items, id: \.self) { Tag(text: $0, tint: tint) } }
        }
    }
}

/// Wellbeing scales shown in the check-in. Moods use 1–5; symptoms use 0–10.
struct JournalScale: Identifiable {
    let id: String
    let name: String
    let max: Int
    let low: String
    let high: String
    let get: (JournalEntry) -> Int?
    let set: (JournalEntry, Int?) -> Void

    func value(_ e: JournalEntry) -> Int? { get(e) }

    static let mood = JournalScale(id: "mood", name: "Mood", max: 5, low: "Low", high: "Great", get: { $0.mood }, set: { $0.mood = $1 })
    static let all: [JournalScale] = [
        mood,
        JournalScale(id: "energy", name: "Energy", max: 5, low: "Drained", high: "Energised", get: { $0.energy }, set: { $0.energy = $1 }),
        JournalScale(id: "sleep", name: "Sleep quality", max: 5, low: "Poor", high: "Great", get: { $0.sleepQuality }, set: { $0.sleepQuality = $1 }),
        JournalScale(id: "stress", name: "Stress", max: 5, low: "Calm", high: "Very stressed", get: { $0.stress }, set: { $0.stress = $1 }),
        JournalScale(id: "appetite", name: "Appetite", max: 5, low: "None", high: "Big", get: { $0.appetite }, set: { $0.appetite = $1 }),
        JournalScale(id: "pain", name: "Pain", max: 10, low: "None", high: "Worst", get: { $0.pain }, set: { $0.pain = $1 }),
        JournalScale(id: "headache", name: "Headache", max: 10, low: "None", high: "Worst", get: { $0.headache }, set: { $0.headache = $1 }),
    ]

    func emoji(_ v: Int) -> String { ["😞", "🙁", "😐", "🙂", "😄"][Swift.max(0, Swift.min(4, v - 1))] }
}

/// Manual measurement kinds (typed in; Apple Health data is never copied here).
enum ObservationKind: String, CaseIterable, Identifiable {
    case weight, systolic = "bp_systolic", diastolic = "bp_diastolic", glucose, temperature, heartRate = "heart_rate", peakFlow = "peak_flow"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .weight: return "Weight"
        case .systolic: return "Blood pressure (top)"
        case .diastolic: return "Blood pressure (bottom)"
        case .glucose: return "Blood glucose"
        case .temperature: return "Temperature"
        case .heartRate: return "Heart rate"
        case .peakFlow: return "Peak flow"
        }
    }
    var unit: String {
        switch self {
        case .weight: return Locale.current.measurementSystem == .us ? "lb" : "kg"
        case .systolic, .diastolic: return "mmHg"
        case .glucose: return Locale.current.measurementSystem == .us ? "mg/dL" : "mmol/L"
        case .temperature: return Locale.current.measurementSystem == .us ? "°F" : "°C"
        case .heartRate: return "bpm"
        case .peakFlow: return "L/min"
        }
    }
}

struct JournalEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let entry: JournalEntry?

    @State private var recordedAt = Date()
    @State private var values: [String: Int] = [:]
    @State private var symptoms: [SymptomDraft] = []
    @State private var observations: [ObservationDraft] = []
    @State private var tags: [String] = []
    @State private var tagText = ""
    @State private var note = ""
    @State private var showMore = false
    @State private var loaded = false

    private static let commonSymptoms = ["Headache", "Nausea", "Dizziness", "Tiredness", "Anxiety", "Trouble sleeping", "Upset stomach", "Dry mouth"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    DatePicker("When", selection: $recordedAt, in: ...Date().addingTimeInterval(3600))
                        .font(.wb(.body, .semibold))
                    WBCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("How are you feeling?").font(.wb(.title3, .bold))
                            HStack(spacing: 8) {
                                ForEach(1...5, id: \.self) { v in
                                    Button {
                                        values["mood"] = values["mood"] == v ? nil : v
                                        Haptics.tap()
                                    } label: {
                                        Text(JournalScale.mood.emoji(v)).font(.system(size: 30))
                                            .frame(maxWidth: .infinity, minHeight: 56)
                                            .background(RoundedRectangle(cornerRadius: 16).fill(values["mood"] == v ? Theme.pink.fill : Theme.sunken))
                                    }
                                    .accessibilityLabel("Mood \(v) of 5")
                                    .accessibilityAddTraits(values["mood"] == v ? .isSelected : [])
                                    .accessibilityIdentifier("journal.mood.\(v)")
                                }
                            }
                        }
                    }
                    WBCard {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(JournalScale.all.dropFirst().prefix(showMore ? 6 : 2)) { s in scaleRow(s) }
                            Button(showMore ? "Fewer" : "More scales") { withAnimation { showMore.toggle() } }
                                .font(.wb(.subheadline, .bold)).frame(minHeight: 44)
                        }
                    }
                    symptomsCard
                    observationsCard
                    WBCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Notes").font(.wb(.headline, .bold))
                            TextField("Anything worth remembering?", text: $note, axis: .vertical)
                                .lineLimit(3...8)
                                .accessibilityIdentifier("journal.note")
                            HStack {
                                TextField("Add a tag", text: $tagText).textInputAutocapitalization(.never).onSubmit(addTag)
                                Button("Add", action: addTag).disabled(tagText.trimmingCharacters(in: .whitespaces).isEmpty).frame(minHeight: 44)
                            }
                            if !tags.isEmpty {
                                HStack { ForEach(tags, id: \.self) { t in
                                    Button { tags.removeAll { $0 == t } } label: { Tag(text: "#\(t) ✕", tint: Theme.sky) }
                                        .accessibilityLabel("Remove tag \(t)")
                                } }
                            }
                        }
                    }
                    Text("Your journal stays on this device unless you turn on cloud sync.").font(.wb(.footnote)).foregroundStyle(Theme.muted)
                }
                .padding(18)
                .readableWidth()
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(entry == nil ? "Check in" : "Edit entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).accessibilityIdentifier("journal.save") }
            }
            .onAppear(perform: load)
        }
    }

    private func scaleRow(_ s: JournalScale) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(s.name).font(.wb(.body, .semibold))
                Spacer()
                if let v = values[s.id] {
                    Text("\(v)/\(s.max)").font(.wb(.body, .bold)).foregroundStyle(Theme.primaryInk)
                    Button { values[s.id] = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(Theme.muted).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Clear \(s.name)")
                } else {
                    Text("Not set").font(.wb(.footnote)).foregroundStyle(Theme.muted)
                }
            }
            Slider(value: Binding(get: { Double(values[s.id] ?? (s.max == 5 ? 3 : 0)) },
                                  set: { values[s.id] = Int($0.rounded()) }),
                   in: Double(s.max == 5 ? 1 : 0)...Double(s.max), step: 1) {
                Text(s.name)
            } minimumValueLabel: { Text(s.low).font(.wb(.caption2)) } maximumValueLabel: { Text(s.high).font(.wb(.caption2)) }
                .tint(Theme.primary)
        }
    }

    private var symptomsCard: some View {
        WBCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Symptoms or side effects").font(.wb(.headline, .bold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Self.commonSymptoms.filter { n in !symptoms.contains { $0.name == n } }, id: \.self) { n in
                            Button("+ \(n)") { symptoms.append(SymptomDraft(name: n)) }.buttonStyle(ChipButtonStyle(selected: false))
                        }
                        Button("+ Other") { symptoms.append(SymptomDraft()) }.buttonStyle(ChipButtonStyle(selected: false))
                    }
                }
                ForEach($symptoms) { $s in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            TextField("Symptom", text: $s.name).font(.wb(.body, .semibold))
                            Button { symptoms.removeAll { $0.id == s.id } } label: { Image(systemName: "trash") }
                                .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Remove \(s.name)")
                        }
                        Stepper("Severity \(s.severity)/10", value: $s.severity, in: 0...10)
                        Picker("Might be from", selection: $s.suspectedMedicationID) {
                            Text("Not sure").tag(UUID?.none)
                            ForEach(model.repo.medications()) { m in Text(m.name).tag(UUID?.some(m.id)) }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.sunken))
                }
                if symptoms.contains(where: { $0.suspectedMedicationID != nil }) {
                    Text("Noting a possible side effect helps you and your clinician spot patterns. It isn't a diagnosis. For severe reactions, get medical help now.")
                        .font(.wb(.footnote)).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private var observationsCard: some View {
        WBCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Measurements").font(.wb(.headline, .bold))
                ForEach($observations) { $o in
                    HStack {
                        Text(ObservationKind(rawValue: o.kind)?.name ?? o.kind).font(.wb(.body))
                        Spacer()
                        TextField("Value", value: $o.value, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 90)
                        Text(o.unit ?? "").foregroundStyle(Theme.muted)
                        Button { observations.removeAll { $0.id == o.id } } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(Theme.muted).frame(minWidth: 44, minHeight: 44).accessibilityLabel("Remove")
                    }
                }
                Menu {
                    ForEach(ObservationKind.allCases) { k in
                        Button(k.name) { observations.append(ObservationDraft(kind: k.rawValue, value: nil, unit: k.unit)) }
                    }
                } label: { Label("Add a measurement", systemImage: "plus.circle").font(.wb(.body, .semibold)).frame(minHeight: 44) }
            }
        }
    }

    private func addTag() {
        let t = tagText.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "#", with: "")
        guard !t.isEmpty, !tags.contains(t), tags.count < 20 else { tagText = ""; return }
        tags.append(String(t.prefix(40)))
        tagText = ""
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let e = entry else { return }
        recordedAt = e.recordedAt
        for s in JournalScale.all { if let v = s.get(e) { values[s.id] = v } }
        note = e.note ?? ""
        tags = e.tags
        symptoms = model.repo.symptoms(entryID: e.id).map { SymptomDraft(id: $0.id, name: $0.name, severity: $0.severity, suspectedMedicationID: $0.suspectedMedicationID) }
        observations = model.repo.observations(entryID: e.id).map { ObservationDraft(id: $0.id, kind: $0.kind, value: $0.value, unit: $0.unit) }
    }

    private func save() {
        let e = entry ?? JournalEntry(recordedAt: recordedAt)
        e.recordedAt = recordedAt
        for s in JournalScale.all { s.set(e, values[s.id]) }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        e.note = n.isEmpty ? nil : String(n.prefix(10_000))
        e.tags = tags
        model.repo.saveJournal(e, isNew: entry == nil, symptoms: symptoms, observations: observations)
        model.changed()
        Haptics.success()
        model.show(entry == nil ? "Check-in saved" : "Entry updated")
        dismiss()
    }
}
