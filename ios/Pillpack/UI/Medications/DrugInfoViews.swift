import SwiftData
import SwiftUI

/// Look up possible matches by imprint. Colour and shape are shown for the person to compare;
/// results are always labelled as possible matches.
struct IdentifyPillView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onChoose: (ImprintMatch) -> Void
    @State private var imprint = ""
    @State private var color = "#FFFFFF"
    @State private var shape: PillShape = .round
    @State private var results: [ImprintMatch] = []
    @State private var state: LoadState = .idle

    enum LoadState: Equatable { case idle, loading, empty(String), failed(String), done }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Letters and numbers on the pill", text: $imprint)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Picker("Shape", selection: $shape) { ForEach(PillShape.allCases) { Text($0.displayName).tag($0) } }
                    ColorRow(title: "Colour", selection: $color)
                    Button("Search") { Task { await search() } }
                        .disabled(imprint.trimmingCharacters(in: .whitespaces).count < 2)
                } footer: {
                    Text("Searches the imprint codes in FDA drug labels (openFDA). Shape and colour help you compare, but can't narrow the search.")
                }
                Section {
                    switch state {
                    case .idle: EmptyView()
                    case .loading: ProgressView().frame(maxWidth: .infinity)
                    case .empty(let m): Text(m).foregroundStyle(.secondary)
                    case .failed(let m): StatusBanner(kind: .warning, text: m)
                    case .done:
                        StatusBanner(kind: .warning, text: "Possible matches only. Many pills share an imprint. Never take a pill you can't identify; ask a pharmacist.")
                        ForEach(results) { r in
                            Button { onChoose(r) } label: {
                                HStack(spacing: 12) {
                                    PillView(form: .tablet, shape: shape, colorHex: color, size: 40)
                                    VStack(alignment: .leading) {
                                        Text(r.name.capitalized).font(.wb(.body, .semibold)).foregroundStyle(Theme.text)
                                        Text([r.generic_name?.capitalized, r.manufacturer].compactMap { $0 }.joined(separator: " · "))
                                            .font(.wb(.caption)).foregroundStyle(Theme.muted)
                                    }
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Identify a pill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func search() async {
        state = .loading
        do {
            let r = try await model.drugs.imprint(imprint)
            results = r.results
            state = r.results.isEmpty ? .empty(r.reason ?? "No labels list that imprint. Check the code or search by name.") : .done
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? "Search failed.")
        }
    }
}

/// Official FDA label text for a medication.
struct DrugInfoView: View {
    @Environment(AppModel.self) private var model
    let name: String
    let rxcui: String?
    @State private var label: LabelResponse?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let label {
                    if label.found, let sections = label.sections {
                        StatusBanner(kind: .info, text: label.disclaimer ?? "Official label text. Not personal medical advice.")
                        ForEach(sections.ordered, id: \.0) { title, text in
                            DisclosureGroup {
                                Text(text).font(.wb(.body)).foregroundStyle(Theme.text).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                            } label: {
                                Text(title).font(.wb(.headline, .bold))
                                    .foregroundStyle(title == "Boxed warning" ? Theme.danger : Theme.text)
                            }
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.card))
                        }
                        if let u = label.dailymed_url, let url = URL(string: u) {
                            Link(destination: url) { Label("Full label on DailyMed", systemImage: "arrow.up.right.square") }
                                .font(.wb(.body, .semibold)).frame(minHeight: 44)
                        }
                        Text("Source: \(label.source?.name ?? "openFDA")\(label.effective_time.map { ", label version \($0)" } ?? "")")
                            .font(.wb(.footnote)).foregroundStyle(Theme.muted)
                    } else {
                        EmptyState(systemImage: "doc.questionmark", title: "No FDA label found",
                                   message: "Supplements and non-U.S. products often have no FDA label. Your pharmacist can help.")
                    }
                } else if let error {
                    StatusBanner(kind: .error, text: error, actionTitle: "Retry") { Task { await load() } }
                } else {
                    ProgressView("Loading label…").frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(18)
            .readableWidth()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        error = nil
        do { label = try await model.drugs.label(rxcui: rxcui, name: name) } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't load the label."
        }
    }
}

/// Interaction check across the current list. Clearly separates a verified screening from
/// label text and from "not available".
struct InteractionsView: View {
    @Environment(AppModel.self) private var model
    @Query(sort: \Medication.name) private var allMeds: [Medication]
    @State private var result: InteractionResponse?
    @State private var error: String?
    @State private var loading = false

    private var meds: [Medication] { allMeds.filter { $0.deletedAt == nil && $0.archivedAt == nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if meds.count < 2 {
                    EmptyState(systemImage: "arrow.triangle.branch", title: "Add at least two medicines",
                               message: "An interaction check compares the medicines on your list.")
                } else {
                    Text("Checking: " + meds.map(\.name).joined(separator: ", ")).font(.wb(.subheadline)).foregroundStyle(Theme.muted)
                    if loading { ProgressView("Checking…").frame(maxWidth: .infinity).padding() }
                    if let error { StatusBanner(kind: .error, text: error, actionTitle: "Retry") { Task { await run() } } }
                    if let r = result {
                        screeningCard(r.screening)
                        SectionHeader(title: "What the labels say")
                        if r.label_mentions.isEmpty {
                            Text("None of these FDA labels name another medicine on your list. That does not mean they're safe together.")
                                .font(.wb(.body)).foregroundStyle(Theme.muted)
                        }
                        ForEach(r.label_mentions) { m in
                            WBCard {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("\(m.label_of.capitalized) label mentions \(m.mentions.capitalized)").font(.wb(.headline, .bold))
                                    Text("\u{201C}\(m.excerpt)\u{201D}").font(.wb(.callout)).foregroundStyle(Theme.text)
                                    if let s = m.source_url, let url = URL(string: s) { Link("Read on DailyMed", destination: url).font(.wb(.subheadline, .semibold)) }
                                }
                            }
                        }
                        if let d = r.disclaimer { Text(d).font(.wb(.footnote)).foregroundStyle(Theme.muted) }
                    }
                }
            }
            .padding(18)
            .readableWidth()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Interactions")
        .navigationBarTitleDisplayMode(.inline)
        .task { if result == nil && meds.count >= 2 { await run() } }
    }

    @ViewBuilder private func screeningCard(_ s: InteractionResponse.Screening) -> some View {
        switch s.status {
        case "checked":
            WBCard(tint: Theme.mint.fill) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Verified screening by \(s.provider ?? "provider")", systemImage: "checkmark.seal.fill").font(.wb(.headline, .bold)).foregroundStyle(Theme.mint.ink)
                    Text("Results from a licensed interaction database. Discuss anything flagged with your pharmacist.").font(.wb(.subheadline)).foregroundStyle(Theme.mint.ink)
                }
            }
        default:
            WBCard(tint: Theme.sun.fill) {
                VStack(alignment: .leading, spacing: 6) {
                    Label(s.status == "unavailable" ? "Verified check not available" : "Check did not complete", systemImage: "exclamationmark.triangle.fill")
                        .font(.wb(.headline, .bold)).foregroundStyle(Theme.sun.ink)
                    Text(s.message ?? "Ask your pharmacist to review your list.").font(.wb(.subheadline)).foregroundStyle(Theme.sun.ink)
                }
            }
            .accessibilityIdentifier("interactions.unavailable")
        }
    }

    private func run() async {
        loading = true
        error = nil
        defer { loading = false }
        do { result = try await model.drugs.interactions(meds.map { ($0.genericName ?? $0.name, $0.rxcui) }) } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "The check couldn't run."
        }
    }
}
