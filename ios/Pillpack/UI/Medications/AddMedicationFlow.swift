import SwiftUI

/// Adding a medication: find it (search, barcode, label, imprint or typing), pick the exact
/// product, fill in the details, then confirm. Lookups only ever pre-fill; nothing is saved until
/// the person has reviewed every field.
struct AddMedicationFlow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum Step: Hashable { case products(String), details, review }

    @State private var path: [Step] = []
    @State private var draft = MedicationDraft()
    @State private var query = ""
    @State private var suggestions: [DrugSuggestion] = []
    @State private var spelling: [String] = []
    @State private var searching = false
    @State private var lookupError: String?
    @State private var scanner: ScannerView.Mode?
    @State private var showIdentify = false
    @State private var notice: String?

    var body: some View {
        NavigationStack(path: $path) {
            find
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .products(let name): ProductPicker(name: name, draft: $draft) { path.append(.details) }
                    case .details: DetailsStep(draft: $draft, notice: notice) { path.append(.review) }
                    case .review: ReviewStep(draft: $draft) { save() }
                    }
                }
        }
        .sheet(item: $scanner) { mode in
            ScannerView(mode: mode, onBarcode: { code in Task { await lookupBarcode(code) } },
                        onText: { text in useLabelText(text) })
        }
        .sheet(isPresented: $showIdentify) {
            IdentifyPillView { match in
                showIdentify = false
                draft.rxcui = match.rxcui
                draft.source = "Pill imprint (possible match)"
                notice = "Pill identification is never certain. Check the name against your pharmacy label."
                path.append(.products(match.generic_name ?? match.name))
            }
        }
    }

    // MARK: Step 1: find

    private var find: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BorderedField(title: "Medication name", text: $query, prompt: "Start typing, e.g. sertraline", autocapitalization: .never)
                    .accessibilityIdentifier("add.search")
                HStack(spacing: 10) {
                    finder("Barcode", "barcode.viewfinder", Theme.sky) { scanner = .barcode }
                    finder("Label", "doc.text.viewfinder", Theme.grape) { scanner = .text }
                    finder("Pill", "pills.circle", Theme.sun) { showIdentify = true }
                }
                if let lookupError { StatusBanner(kind: .warning, text: lookupError) }
                if searching { ProgressView("Searching RxNorm…").frame(maxWidth: .infinity).padding() }
                ForEach(suggestions.filter(\.isUseful)) { s in
                    Button {
                        draft.rxcui = s.rxcui
                        draft.source = "RxNorm (U.S. National Library of Medicine)"
                        path.append(.products(s.name))
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name.capitalized).font(.wb(.headline, .semibold)).foregroundStyle(Theme.text)
                                Text(kindLabel(s.tty)).font(.wb(.caption)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(Theme.muted)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.border, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
                if !spelling.isEmpty {
                    Text("Did you mean").font(.wb(.subheadline, .semibold)).foregroundStyle(Theme.muted)
                    FlowChips(items: spelling) { query = $0 }
                }
                Button {
                    draft = MedicationDraft()
                    draft.name = query.trimmingCharacters(in: .whitespaces).capitalized
                    draft.source = "Typed by you"
                    path.append(.details)
                } label: {
                    Label(query.isEmpty ? "Enter details myself" : "Use \"\(query)\" as typed", systemImage: "keyboard")
                }
                .buttonStyle(ChunkyButtonStyle.quiet)
                .accessibilityIdentifier("add.manual")
                Text("Drug names come from RxNorm (U.S. National Library of Medicine). Supplements and medicines from other countries may not be listed: just type them.")
                    .font(.wb(.footnote)).foregroundStyle(Theme.muted)
            }
            .padding(18)
            .readableWidth()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Add medication")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .task(id: query) { await search() }
    }

    private func finder(_ title: String, _ icon: String, _ tint: Theme.Tint, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 24, weight: .bold))
                Text(title).font(.wb(.subheadline, .bold))
            }
            .foregroundStyle(tint.ink)
            .frame(maxWidth: .infinity, minHeight: 76)
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(tint.fill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scan or identify by \(title.lowercased())")
    }

    private func kindLabel(_ tty: String?) -> String {
        switch tty {
        case "IN", "PIN", "MIN": return "Ingredient"
        case "BN": return "Brand"
        case "SBD", "BPCK": return "Branded product"
        case "SCD", "GPCK": return "Generic product"
        default: return "Medicine"
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 3 else { suggestions = []; spelling = []; lookupError = nil; return }
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let r = try await model.drugs.suggest(q)
            guard !Task.isCancelled else { return }
            suggestions = r.results
            spelling = r.suggestions ?? []
            lookupError = nil
        } catch {
            suggestions = []
            lookupError = (error as? LocalizedError)?.errorDescription.map { "Search isn't available right now. \($0) You can still enter the details yourself." }
        }
    }

    private func lookupBarcode(_ code: String) async {
        do {
            let r = try await model.drugs.ndc(code)
            if r.found, let p = r.product {
                var d = MedicationDraft()
                let parsed = ProductNameParser.parse([p.generic_name, p.strength, p.dosage_form].compactMap { $0 }.joined(separator: " "))
                d.name = (p.brand_name ?? parsed.displayName ?? p.generic_name ?? "").capitalized
                d.genericName = p.generic_name?.capitalized ?? ""
                d.brandName = p.brand_name ?? ""
                d.ndc = p.ndc
                d.rxcui = p.rxcui?.first
                d.strength = parsed.strength
                d.strengthUnit = parsed.unit ?? "mg"
                if let f = ProductNameParser.form(from: p.dosage_form ?? "") { d.form = f; d.doseUnit = f.defaultDoseUnit }
                d.source = "Barcode (FDA NDC Directory, \(p.ndc))"
                draft = d
                notice = nil
                path.append(.details)
            } else {
                lookupError = r.reason ?? "That barcode wasn't found. Try searching by name."
            }
        } catch {
            lookupError = (error as? LocalizedError)?.errorDescription ?? "Lookup failed. Try searching by name."
        }
    }

    private func useLabelText(_ text: String) {
        let r = LabelTextParser.parse(text)
        var d = MedicationDraft()
        d.name = r.name ?? ""
        d.strength = r.strength
        d.strengthUnit = r.strengthUnit ?? "mg"
        if let a = r.doseAmount { d.doseAmount = a }
        if let n = r.timesPerDay {
            d.schedule.times = n == 1 ? [DoseTime(hour: 8, minute: 0)]
                : n == 2 ? [DoseTime(hour: 8, minute: 0), DoseTime(hour: 20, minute: 0)]
                : n == 3 ? [DoseTime(hour: 8, minute: 0), DoseTime(hour: 14, minute: 0), DoseTime(hour: 20, minute: 0)]
                : DoseSchedule.everyHours(24 / n, from: DoseTime(hour: 6, minute: 0))
        }
        d.rxNumber = r.rxNumber ?? ""
        d.prescriber = r.prescriber ?? ""
        d.refillsRemaining = r.refills
        if let q = r.quantity { d.inventoryEnabled = true; d.initialStock = q }
        d.source = "Pharmacy label scan (read on your iPhone)"
        draft = d
        notice = "Text recognition can misread labels. Check every field against your label."
        path.append(.details)
    }

    private func save() {
        let med = model.repo.addMedication(draft)
        Haptics.success()
        model.show("Added \(med.name)")
        model.changed()
        Task { if model.notifications.authorization == .notDetermined { await model.notifications.requestAuthorization(); model.changed(sync: false) } }
        dismiss()
    }
}

extension ScannerView.Mode: Identifiable {
    var id: Int { self == .barcode ? 0 : 1 }
}

/// Step 2: choose the exact product (strength and form) for a name.
private struct ProductPicker: View {
    @Environment(AppModel.self) private var model
    let name: String
    @Binding var draft: MedicationDraft
    let next: () -> Void
    @State private var products: [DrugSuggestion] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            Section {
                if loading { ProgressView().frame(maxWidth: .infinity) }
                if let error { StatusBanner(kind: .warning, text: error) }
                ForEach(products) { p in
                    Button { choose(p.name, rxcui: p.rxcui) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(.wb(.body, .semibold)).foregroundStyle(Theme.text)
                            if p.tty == "SBD" || p.tty == "BPCK" { Text("Brand").font(.wb(.caption)).foregroundStyle(Theme.muted) }
                        }
                        .frame(minHeight: 44, alignment: .leading)
                    }
                }
            } header: { Text("Which one is on your label?") } footer: {
                Text("From RxNorm, U.S. National Library of Medicine.")
            }
            Section {
                Button("None of these: I'll enter the strength") { choose(name, rxcui: draft.rxcui) }
                    .accessibilityIdentifier("products.none")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle(name.capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                products = try await model.drugs.products(name).results
                if products.isEmpty { error = "No products found for this name." }
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription
            }
            loading = false
        }
    }

    private func choose(_ productName: String, rxcui: String?) {
        let p = ProductNameParser.parse(productName)
        var d = draft
        d.name = p.displayName ?? name.capitalized
        d.genericName = p.ingredient?.capitalized ?? ""
        d.brandName = p.brand ?? ""
        d.rxcui = rxcui
        d.strength = p.strength
        d.strengthUnit = p.unit ?? "mg"
        if let f = p.form { d.form = f; d.doseUnit = f.defaultDoseUnit }
        draft = d
        next()
    }
}

/// Step 4: confirm. Required before saving.
/// Step 3: every field. A separate view with a binding, so it always sees the current draft
/// (views built inside navigationDestination can otherwise keep a stale copy).
private struct DetailsStep: View {
    @Binding var draft: MedicationDraft
    let notice: String?
    let next: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let notice { StatusBanner(kind: .info, text: notice).padding(.horizontal, 16).padding(.top, 8) }
            MedicationFormView(draft: $draft, isNew: true)
            Button("Review", action: next)
                .buttonStyle(ChunkyButtonStyle.primary)
                .disabled(!draft.isValid)
                .padding(16)
                .accessibilityIdentifier("add.review")
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ReviewStep: View {
    @Binding var draft: MedicationDraft
    let save: () -> Void
    @State private var confirmed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                WBCard {
                    HStack(spacing: 14) {
                        PillView(form: draft.form, shape: draft.shape, colorHex: draft.colorHex, size: 60)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(draft.name).font(.wb(.title2, .heavy)).foregroundStyle(Theme.text)
                            if let s = draft.strength { Text("\(s.cleanString) \(draft.strengthUnit) · \(draft.form.displayName)").foregroundStyle(Theme.muted) }
                        }
                    }
                }
                WBCard {
                    VStack(alignment: .leading, spacing: 10) {
                        row("Each dose", "\(draft.doseAmount.cleanString) \(NotificationPlanner.unit(draft.doseUnit, draft.doseAmount))")
                        row("Schedule", draft.isPRN ? "As needed" : draft.schedule.summary(using: AppModel.timeString))
                        if draft.food != .none { row("Food", draft.food.displayName) }
                        if draft.hasEndDate { row("Ends", draft.endDate.formatted(date: .abbreviated, time: .omitted)) }
                        if draft.inventoryEnabled { row("Supply", draft.initialStock.map { "\($0.cleanString) on hand" } ?? "Tracking on") }
                        row("Found via", draft.source)
                    }
                }
                StatusBanner(kind: .info, text: "Lookups and scans can be wrong. Make sure the name, strength and dose match your prescription label exactly.")
                Toggle(isOn: $confirmed) {
                    Text("I've checked these details against my label").font(.wb(.body, .semibold))
                }
                .toggleStyle(.switch)
                .tint(Theme.success)
                .accessibilityIdentifier("review.confirm")
                Button("Save medication", action: save)
                    .buttonStyle(ChunkyButtonStyle.success)
                    .disabled(!confirmed)
                    .accessibilityIdentifier("review.save")
            }
            .padding(18)
            .readableWidth()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Confirm")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).font(.wb(.subheadline, .semibold)).foregroundStyle(Theme.muted).frame(width: 96, alignment: .leading)
            Text(v).font(.wb(.body)).foregroundStyle(Theme.text)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Wrapping row of small buttons.
struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    Button(item) { onTap(item) }.buttonStyle(ChipButtonStyle(selected: false))
                }
            }
        }
    }
}
