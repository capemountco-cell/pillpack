import SwiftUI

/// All medication fields. Used as the last step of adding and for editing.
struct MedicationFormView: View {
    @Binding var draft: MedicationDraft
    var isNew: Bool

    var body: some View {
        Form {
            Section("Medication") {
                TextField("Name", text: $draft.name).font(.wb(.body, .semibold))
                    .accessibilityIdentifier("editor.name")
                Picker("Type", selection: $draft.category) {
                    ForEach(MedicationCategory.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Form", selection: $draft.form) {
                    ForEach(MedicationForm.allCases) { Text($0.displayName).tag($0) }
                }
                .onChange(of: draft.form) { _, f in draft.doseUnit = f.defaultDoseUnit }
                HStack {
                    Text("Strength")
                    Spacer()
                    TextField("e.g. 50", value: $draft.strength, format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 90)
                    Picker("Unit", selection: $draft.strengthUnit) {
                        ForEach(["mg", "mcg", "g", "mL", "mg/mL", "IU", "unit", "%"], id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 110)
                }
                TextField("Brand name (optional)", text: $draft.brandName)
                TextField("Generic name (optional)", text: $draft.genericName)
                Toggle("Prescription medicine", isOn: $draft.isPrescription)
            }

            Section {
                Stepper(value: $draft.doseAmount, in: 0.25...50, step: 0.25) {
                    Text("Each dose: \(draft.doseAmount.cleanString) \(NotificationPlanner.unit(draft.doseUnit, draft.doseAmount))")
                }
                .accessibilityIdentifier("editor.doseAmount")
                Picker("Food", selection: $draft.food) {
                    ForEach(FoodInstruction.allCases) { Text($0.displayName).tag($0) }
                }
                TextField("Instructions from your prescriber", text: $draft.instructions, axis: .vertical)
            } header: { Text("Dose") } footer: {
                Text("Enter the dose exactly as prescribed. Pillpack never suggests or changes doses.")
            }

            ScheduleSection(draft: $draft)

            Section {
                DatePicker("Starts", selection: $draft.startDate, displayedComponents: .date)
                Toggle("Temporary course (has an end date)", isOn: $draft.hasEndDate)
                if draft.hasEndDate {
                    DatePicker("Last day", selection: $draft.endDate, in: draft.startDate..., displayedComponents: .date)
                }
            } header: { Text("Dates") }

            if !draft.isPRN {
                Section {
                    Toggle("Remind me", isOn: $draft.reminders.enabled)
                    if draft.reminders.enabled {
                        Picker("Follow-up if not logged", selection: $draft.reminders.followUpMinutes) {
                            Text("Off").tag(Int?.none)
                            ForEach([15, 30, 60, 120], id: \.self) { Text("After \($0) min").tag(Int?.some($0)) }
                        }
                        Picker("Snooze length", selection: $draft.reminders.snoozeMinutes) {
                            ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
                        }
                    }
                } header: { Text("Reminders") } footer: {
                    Text("Reminders are standard notifications. Focus modes and Do Not Disturb can silence them.")
                }
            }

            Section {
                Toggle("Track how many I have", isOn: $draft.inventoryEnabled.animation())
                    .accessibilityIdentifier("editor.inventory")
                if draft.inventoryEnabled {
                    if isNew {
                        HStack {
                            Text("I have")
                            Spacer()
                            TextField("count", value: $draft.initialStock, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 100)
                                .accessibilityIdentifier("editor.stock")
                            Text(draft.doseUnit + "s").foregroundStyle(.secondary)
                        }
                    }
                    Stepper("Warn when \(draft.lowStockDays) days are left", value: $draft.lowStockDays, in: 1...60)
                    Toggle("Refill reminders", isOn: $draft.reminders.refillReminders)
                    Stepper(value: Binding(get: { draft.refillsRemaining ?? 0 }, set: { draft.refillsRemaining = $0 }), in: 0...99) {
                        Text("Refills left: \(draft.refillsRemaining.map(String.init) ?? "unknown")")
                    }
                    Toggle("Prescription expires", isOn: $draft.hasPrescriptionExpiry)
                    if draft.hasPrescriptionExpiry {
                        DatePicker("Expires on", selection: $draft.prescriptionExpires, displayedComponents: .date)
                    }
                }
            } header: { Text("Supply") }

            Section("Looks like") {
                PillPreviewRow(draft: draft)
                Picker("Shape", selection: $draft.shape) {
                    ForEach(PillShape.allCases) { Text($0.displayName).tag($0) }
                }
                ColorRow(title: "Colour", selection: $draft.colorHex)
                TextField("Imprint (letters/numbers on the pill)", text: $draft.imprint)
                    .textInputAutocapitalization(.characters)
            }

            Section("Prescriber and pharmacy") {
                TextField("Prescriber", text: $draft.prescriber)
                TextField("Pharmacy", text: $draft.pharmacyName)
                TextField("Pharmacy phone", text: $draft.pharmacyPhone).keyboardType(.phonePad)
                TextField("Rx number", text: $draft.rxNumber)
            }

            Section("Notes") {
                TextField("Anything you want to remember", text: $draft.notes, axis: .vertical).lineLimit(3...8)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
    }
}

private struct PillPreviewRow: View {
    let draft: MedicationDraft
    var body: some View {
        HStack(spacing: 12) {
            PillView(form: draft.form, shape: draft.shape, colorHex: draft.colorHex, secondaryHex: draft.secondaryColorHex, size: 56)
            VStack(alignment: .leading) {
                Text(draft.name.isEmpty ? "Your medication" : draft.name).font(.wb(.headline, .bold))
                Text("Helps you recognise it at a glance").font(.wb(.caption)).foregroundStyle(.secondary)
            }
        }
    }
}

struct ColorRow: View {
    let title: String
    @Binding var selection: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Theme.pillColors, id: \.self) { hex in
                        Button { selection = hex } label: {
                            Circle().fill(Color(hexString: hex))
                                .frame(width: 34, height: 34)
                                .overlay(Circle().strokeBorder(Theme.border, lineWidth: 1))
                                .overlay(Circle().strokeBorder(Theme.primary, lineWidth: selection == hex ? 3 : 0).padding(-4))
                                .frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(colorName(hex))
                        .accessibilityAddTraits(selection == hex ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func colorName(_ hex: String) -> String {
        let names = ["#FFFFFF": "White", "#F4A7B9": "Pink", "#F7C873": "Yellow", "#F29D52": "Orange", "#E2335F": "Red",
                     "#8FC9F0": "Light blue", "#2374C8": "Blue", "#9AD8B5": "Light green", "#128A5E": "Green",
                     "#C7B2EE": "Purple", "#B98B6E": "Brown", "#9E9AA2": "Grey", "#3B3440": "Black"]
        return names[hex] ?? "Colour"
    }
}

private struct ScheduleSection: View {
    @Binding var draft: MedicationDraft

    var body: some View {
        Section {
            Picker("How often", selection: kindBinding) {
                ForEach(ScheduleKind.allCases) { Text($0.displayName).tag($0) }
            }
            .accessibilityIdentifier("editor.kind")
            if !draft.isPRN {
                switch draft.schedule.kind {
                case .weekdays:
                    WeekdayPicker(selection: $draft.schedule.weekdays)
                case .interval:
                    Stepper("Every \(draft.schedule.intervalDays ?? 2) days", value: Binding(get: { draft.schedule.intervalDays ?? 2 }, set: { draft.schedule.intervalDays = $0 }), in: 2...60)
                case .cycle:
                    Stepper("\(draft.schedule.cycleOnDays ?? 21) days on", value: Binding(get: { draft.schedule.cycleOnDays ?? 21 }, set: { draft.schedule.cycleOnDays = $0 }), in: 1...120)
                    Stepper("\(draft.schedule.cycleOffDays ?? 7) days off", value: Binding(get: { draft.schedule.cycleOffDays ?? 7 }, set: { draft.schedule.cycleOffDays = $0 }), in: 1...120)
                default:
                    EmptyView()
                }
                ForEach(Array(draft.schedule.times.enumerated()), id: \.offset) { index, _ in
                    HStack {
                        DatePicker("Dose \(index + 1)", selection: timeBinding(index), displayedComponents: .hourAndMinute)
                        if draft.schedule.times.count > 1 {
                            Button(role: .destructive) { draft.schedule.times.remove(at: index) } label: {
                                Image(systemName: "minus.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel("Remove dose \(index + 1)")
                        }
                    }
                }
                if draft.schedule.times.count < 12 {
                    Button { addTime() } label: { Label("Add a time", systemImage: "plus.circle.fill") }
                        .accessibilityIdentifier("editor.addTime")
                }
                Menu("Quick set") {
                    Button("Once a day (8 am)") { draft.schedule.times = [DoseTime(hour: 8, minute: 0)] }
                    Button("Twice a day (8 am, 8 pm)") { draft.schedule.times = [DoseTime(hour: 8, minute: 0), DoseTime(hour: 20, minute: 0)] }
                    Button("Three times (8, 2, 8)") { draft.schedule.times = [DoseTime(hour: 8, minute: 0), DoseTime(hour: 14, minute: 0), DoseTime(hour: 20, minute: 0)] }
                    Button("Every 8 hours from 6 am") { draft.schedule.times = DoseSchedule.everyHours(8, from: DoseTime(hour: 6, minute: 0)) }
                    Button("Every 6 hours from 6 am") { draft.schedule.times = DoseSchedule.everyHours(6, from: DoseTime(hour: 6, minute: 0)) }
                }
                AlternatingEditor(amounts: $draft.schedule.alternatingAmounts, unit: draft.doseUnit)
                Toggle("Keep home time zone when travelling", isOn: Binding(
                    get: { draft.schedule.timeZoneMode == .fixed },
                    set: { on in
                        draft.schedule.timeZoneMode = on ? .fixed : .floating
                        draft.schedule.fixedTimeZone = on ? TimeZone.current.identifier : nil
                    }))
            }
        } header: { Text("Schedule") } footer: {
            Text(draft.isPRN ? "No reminders for as-needed medicines. Log a dose from Today whenever you take one."
                 : draft.schedule.timeZoneMode == .fixed
                    ? "Doses stay at the same moment in \(draft.schedule.fixedTimeZone ?? "your home time zone"), wherever you are. Useful for time-critical medicines."
                    : "Doses follow your local clock when you travel. Daylight-saving changes are handled for you.")
        }
    }

    private var kindBinding: Binding<ScheduleKind> {
        Binding(get: { draft.isPRN ? .asNeeded : draft.schedule.kind },
                set: { k in
                    draft.isPRN = k == .asNeeded
                    if k != .asNeeded {
                        draft.schedule.kind = k
                        if draft.schedule.times.isEmpty { draft.schedule.times = [DoseTime(hour: 8, minute: 0)] }
                        if k == .weekdays && draft.schedule.weekdays.isEmpty { draft.schedule.weekdays = [2, 3, 4, 5, 6] }
                        if k == .interval && draft.schedule.intervalDays == nil { draft.schedule.intervalDays = 2 }
                        if k == .cycle { draft.schedule.cycleOnDays = draft.schedule.cycleOnDays ?? 21; draft.schedule.cycleOffDays = draft.schedule.cycleOffDays ?? 7 }
                    }
                })
    }

    private func timeBinding(_ i: Int) -> Binding<Date> {
        Binding(get: {
            guard i < draft.schedule.times.count else { return Date() }
            let t = draft.schedule.times[i]
            return Calendar.current.date(from: DateComponents(hour: t.hour, minute: t.minute)) ?? Date()
        }, set: { d in
            guard i < draft.schedule.times.count else { return }
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            draft.schedule.times[i] = DoseTime(hour: c.hour ?? 8, minute: c.minute ?? 0, amount: draft.schedule.times[i].amount)
        })
    }

    private func addTime() {
        let last = draft.schedule.times.max() ?? DoseTime(hour: 8, minute: 0)
        draft.schedule.times.append(DoseTime(hour: min(23, last.hour + 4), minute: last.minute))
    }
}

private struct WeekdayPicker: View {
    @Binding var selection: [Int]
    var body: some View {
        HStack(spacing: 6) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { d in
                let on = selection.contains(d)
                Button {
                    if on { selection.removeAll { $0 == d } } else { selection.append(d) }
                } label: {
                    Text(String(Weekday.shortName(d)?.prefix(2) ?? ""))
                        .font(.wb(.subheadline, .bold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12).fill(on ? Theme.pink.fill : Theme.sunken))
                        .foregroundStyle(on ? Theme.pink.ink : Theme.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Weekday.name(d) ?? "")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

private struct AlternatingEditor: View {
    @Binding var amounts: [Double]
    let unit: String

    var body: some View {
        Toggle("Alternate doses by day", isOn: Binding(get: { !amounts.isEmpty }, set: { amounts = $0 ? [1, 2] : [] }))
        if !amounts.isEmpty {
            ForEach(amounts.indices, id: \.self) { i in
                Stepper("Day \(i + 1): \(amounts[i].cleanString) \(unit)", value: Binding(get: { amounts[i] }, set: { amounts[i] = $0 }), in: 0.25...50, step: 0.25)
            }
            HStack {
                if amounts.count < 7 { Button("Add day") { amounts.append(amounts.last ?? 1) }.buttonStyle(.borderless) }
                Spacer()
                if amounts.count > 2 { Button("Remove day", role: .destructive) { amounts.removeLast() }.buttonStyle(.borderless) }
            }
        }
    }
}
