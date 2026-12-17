import SwiftData
import SwiftUI

struct MedicationsView: View {
    @Environment(AppModel.self) private var model
    @Query(sort: \Medication.name) private var allMeds: [Medication]
    @State private var search = ""
    @State private var toDelete: Medication?

    private var active: [Medication] { filtered.filter { $0.archivedAt == nil } }
    private var archived: [Medication] { filtered.filter { $0.archivedAt != nil } }
    private var filtered: [Medication] {
        allMeds.filter { $0.deletedAt == nil && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        NavigationStack {
            List {
                if allMeds.filter({ $0.deletedAt == nil }).isEmpty {
                    EmptyState(systemImage: "pills.fill", title: "No medications yet",
                               message: "Add prescriptions, over-the-counter medicines, vitamins and supplements.",
                               tint: Theme.pink, actionTitle: "Add medication") { model.showAddMedication = true }
                        .listRowBackground(Color.clear)
                } else {
                    if active.count >= 2 {
                        NavigationLink { InteractionsView() } label: {
                            Label("Check interactions", systemImage: "arrow.triangle.branch").font(.wb(.body, .semibold))
                        }
                        .listRowBackground(Theme.card)
                    }
                    Section("Taking now") {
                        ForEach(active) { med in row(med) }
                    }
                    if !archived.isEmpty {
                        Section("Stopped") {
                            ForEach(archived) { med in row(med) }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .searchable(text: $search, prompt: "Search medications")
            .navigationTitle("Medications")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.showAddMedication = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add medication")
                }
            }
            .navigationDestination(for: UUID.self) { id in MedicationDetailView(medicationID: id) }
            .confirmationDialog("Delete this medication and all its history?", isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let m = toDelete { model.repo.delete(m); model.changed(); model.show("Deleted \(m.name)", style: .info) }
                    toDelete = nil
                }
            } message: {
                Text("If you've stopped taking it, choose Stop instead to keep your history.")
            }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 70) }
        }
    }

    private func row(_ med: Medication) -> some View {
        NavigationLink(value: med.id) {
            HStack(spacing: 12) {
                PillView(form: med.form, shape: med.shape, colorHex: med.colorHex, secondaryHex: med.secondaryColorHex, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(med.name).font(.wb(.headline, .bold)).foregroundStyle(Theme.text)
                    Text([med.strengthText, med.isPRN ? "As needed" : med.schedule.summary(using: AppModel.timeString)].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.wb(.subheadline)).foregroundStyle(Theme.muted).lineLimit(2)
                    if med.inventoryEnabled {
                        let f = model.repo.forecast(med)
                        Tag(text: f.daysRemaining.map { "\(f.onHand.cleanString) left · ~\(Int($0))d" } ?? "\(f.onHand.cleanString) left",
                            tint: f.isLow ? Theme.pink : Theme.mint, systemImage: "shippingbox.fill")
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Theme.card)
        .accessibilityIdentifier("med.\(med.name)")
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { toDelete = med } label: { Label("Delete", systemImage: "trash") }
            Button { model.repo.setArchived(med, med.archivedAt == nil); model.changed() } label: {
                Label(med.archivedAt == nil ? "Stop" : "Restart", systemImage: med.archivedAt == nil ? "pause.circle" : "play.circle")
            }
            .tint(.orange)
        }
        .contextMenu {
            Button { model.repo.setArchived(med, med.archivedAt == nil); model.changed() } label: {
                Label(med.archivedAt == nil ? "Stop taking" : "Restart", systemImage: "pause.circle")
            }
            Button(role: .destructive) { toDelete = med } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

struct MedicationDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let medicationID: UUID
    @State private var editing = false
    @State private var draft = MedicationDraft()
    @State private var showRefill = false
    @State private var showCount = false

    var body: some View {
        let _ = model.dataVersion
        if let med = model.repo.medication(medicationID), med.deletedAt == nil {
            content(med)
        } else {
            EmptyState(systemImage: "questionmark", title: "Medication not found", message: "It may have been deleted on another device.")
        }
    }

    private func content(_ med: Medication) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                WBCard {
                    HStack(spacing: 14) {
                        PillView(form: med.form, shape: med.shape, colorHex: med.colorHex, secondaryHex: med.secondaryColorHex, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(med.name).font(.wb(.title2, .heavy)).foregroundStyle(Theme.text)
                            Text([med.strengthText, med.form.displayName, med.category == .medication ? nil : med.category.displayName]
                                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .foregroundStyle(Theme.muted)
                            if med.archivedAt != nil { Tag(text: "Stopped", tint: Theme.sand) }
                        }
                    }
                }
                WBCard {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader(title: "How you take it")
                        Text("\(med.doseText) · \(med.isPRN ? "As needed" : med.schedule.summary(using: AppModel.timeString))").font(.wb(.body))
                        if let food = med.food.shortLabel { Tag(text: food, tint: Theme.sun, systemImage: "fork.knife") }
                        if let i = med.instructions { Text(i).font(.wb(.callout)).foregroundStyle(Theme.muted) }
                        if let end = med.endDate { Text("Course ends \(end.startDate(in: model.calendar).formatted(date: .abbreviated, time: .omitted))").font(.wb(.callout)) }
                        if let next = ScheduleEngine.nextOccurrence(for: med.spec, after: Date(), calendar: model.calendar) {
                            Text("Next: \(next.scheduledAt.formatted(date: .abbreviated, time: .shortened))").font(.wb(.callout, .semibold)).foregroundStyle(Theme.primaryInk)
                        }
                    }
                }
                supply(med)
                NavigationLink { DrugInfoView(name: med.genericName ?? med.name, rxcui: med.rxcui) } label: {
                    Label("Drug information (FDA label)", systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(ChunkyButtonStyle.quiet)
                if med.prescriber != nil || med.pharmacyName != nil || med.rxNumber != nil {
                    WBCard {
                        VStack(alignment: .leading, spacing: 6) {
                            SectionHeader(title: "Prescription")
                            if let p = med.prescriber { Text("Prescriber: \(p)") }
                            if let p = med.pharmacyName { Text("Pharmacy: \(p)") }
                            if let p = med.pharmacyPhone, let url = URL(string: "tel:\(p.filter { $0.isNumber || $0 == "+" })") {
                                Link("Call \(p)", destination: url).frame(minHeight: 44)
                            }
                            if let r = med.rxNumber { Text("Rx \(r)") }
                            if let e = med.prescriptionExpires { Text("Prescription expires \(e.startDate(in: model.calendar).formatted(date: .abbreviated, time: .omitted))") }
                        }
                        .font(.wb(.body))
                    }
                }
                let changes = model.repo.changes(for: med.id)
                if !changes.isEmpty {
                    WBCard {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeader(title: "Change history")
                            ForEach(changes.prefix(10)) { c in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.summary).font(.wb(.callout))
                                    Text(c.changedAt.formatted(date: .abbreviated, time: .shortened)).font(.wb(.caption)).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                }
                if let n = med.notes { WBCard { Text(n).font(.wb(.body)) } }
                Button(med.archivedAt == nil ? "Stop taking" : "Restart") {
                    model.repo.setArchived(med, med.archivedAt == nil)
                    model.changed()
                }
                .buttonStyle(ChunkyButtonStyle.quiet)
                Spacer(minLength: 90)
            }
            .padding(18)
            .readableWidth()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(med.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { draft = MedicationDraft(med); editing = true }.accessibilityIdentifier("detail.edit")
            }
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                MedicationFormView(draft: $draft, isNew: false)
                    .navigationTitle("Edit")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                model.repo.update(med, with: draft)
                                model.changed()
                                model.show("Saved")
                                editing = false
                            }
                            .disabled(!draft.isValid)
                        }
                    }
            }
        }
        .sheet(isPresented: $showRefill) { RefillSheet(medication: med) }
        .sheet(isPresented: $showCount) { CountSheet(medication: med) }
    }

    @ViewBuilder private func supply(_ med: Medication) -> some View {
        WBCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Supply")
                if med.inventoryEnabled {
                    let f = model.repo.forecast(med)
                    HStack(alignment: .firstTextBaseline) {
                        Text(f.onHand.cleanString).font(.wb(.largeTitle, .heavy)).foregroundStyle(f.isLow ? Theme.danger : Theme.text)
                        Text("\(med.doseUnit)s left").foregroundStyle(Theme.muted)
                    }
                    if let d = f.daysRemaining, let out = f.runsOutOn {
                        Text("About \(Int(d)) days at your current schedule · runs out around \(out.formatted(date: .abbreviated, time: .omitted))")
                            .font(.wb(.callout)).foregroundStyle(Theme.muted)
                    }
                    if let r = med.refillsRemaining { Text("\(r) refills left on this prescription").font(.wb(.callout)) }
                    HStack {
                        Button("Add refill") { showRefill = true }.buttonStyle(ChunkyButtonStyle(fullWidth: true, height: 48))
                        Button("Count") { showCount = true }.buttonStyle(ChunkyButtonStyle(face: Theme.card, edge: Theme.edge, foreground: Theme.text, fullWidth: true, height: 48))
                    }
                    let refills = model.repo.refills(for: med.id)
                    if !refills.isEmpty {
                        Text("Refill history").font(.wb(.subheadline, .bold)).padding(.top, 4)
                        ForEach(refills.prefix(6)) { r in
                            HStack {
                                Text("+\(r.quantity.cleanString)").font(.wb(.body, .bold))
                                Text(r.filledOn.startDate(in: model.calendar).formatted(date: .abbreviated, time: .omitted)).foregroundStyle(Theme.muted)
                                if let p = r.pharmacyName { Text(p).foregroundStyle(Theme.muted).lineLimit(1) }
                                Spacer()
                                Button(role: .destructive) { model.repo.deleteRefill(r); model.changed() } label: { Image(systemName: "trash") }
                                    .frame(minWidth: 44, minHeight: 44)
                                    .accessibilityLabel("Delete refill")
                            }
                        }
                    }
                } else {
                    Text("Track how many you have to get a heads-up before you run out.").font(.wb(.callout)).foregroundStyle(Theme.muted)
                    Button("Start tracking") { showCount = true }.buttonStyle(ChunkyButtonStyle(fullWidth: false, height: 48))
                }
            }
        }
    }
}

struct RefillSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let medication: Medication
    @State private var quantity: Double? = 30
    @State private var date = Date()
    @State private var pharmacy = ""
    @State private var rx = ""
    @State private var cost: Double?

    var body: some View {
        NavigationStack {
            Form {
                HStack { Text("Quantity"); Spacer(); TextField("30", value: $quantity, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                DatePicker("Filled on", selection: $date, in: ...Date(), displayedComponents: .date)
                TextField("Pharmacy", text: $pharmacy)
                TextField("Rx number", text: $rx)
                HStack { Text("Cost"); Spacer(); TextField("optional", value: $cost, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
            }
            .navigationTitle("Add refill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        guard let q = quantity, q > 0 else { return }
                        model.repo.addRefill(medication, quantity: q, filledOn: LocalDate(date, calendar: model.calendar),
                                             pharmacy: pharmacy, rxNumber: rx, cost: cost)
                        model.changed()
                        model.show("Added \(q.cleanString) to \(medication.name)")
                        dismiss()
                    }
                    .disabled((quantity ?? 0) <= 0)
                }
            }
            .onAppear { pharmacy = medication.pharmacyName ?? ""; rx = medication.rxNumber ?? "" }
        }
        .presentationDetents([.medium, .large])
    }
}

struct CountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let medication: Medication
    @State private var count: Double?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("I have")
                        Spacer()
                        TextField("0", value: $count, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        Text("\(medication.doseUnit)s").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Pillpack records the difference as an adjustment, so your history stays complete.")
                }
            }
            .navigationTitle("Count what's left")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let c = count, c >= 0 else { return }
                        if !medication.inventoryEnabled { medication.inventoryEnabled = true; medication.touch() }
                        model.repo.setStock(medication, count: c, note: nil)
                        model.repo.save()
                        model.changed()
                        dismiss()
                    }
                    .disabled(count == nil)
                }
            }
            .onAppear { if medication.inventoryEnabled { count = model.repo.onHand(medication) } }
        }
        .presentationDetents([.medium])
    }
}
