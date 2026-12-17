import Charts
import SwiftUI

struct InsightsView: View {
    @Environment(AppModel.self) private var model
    @State private var days = 30
    @State private var bundle: InsightBundle?
    @State private var loading = false
    @State private var seriesKey: String?
    @State private var showReport = false
    @State private var showAI = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Period", selection: $days) {
                        Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("insights.period")

                    if let b = bundle {
                        if b.overall.resolved == 0 && b.series.isEmpty {
                            EmptyState(systemImage: "chart.bar.xaxis", title: "Insights grow with your data",
                                       message: "Log doses and check in for a week or two. Patterns will appear here, with how sure we are about each.")
                        } else {
                            summaryCards(b)
                            adherenceChart(b)
                            dayPartChart(b)
                            if !b.series.isEmpty { seriesChart(b) }
                            findings(b)
                        }
                        HStack(spacing: 12) {
                            Button { showReport = true } label: { Label("Report", systemImage: "doc.richtext") }
                                .buttonStyle(ChunkyButtonStyle.blue)
                                .accessibilityIdentifier("insights.report")
                            Button { showAI = true } label: { Label("AI summary", systemImage: "sparkles") }
                                .buttonStyle(ChunkyButtonStyle.quiet)
                        }
                    } else {
                        ProgressView("Crunching numbers on your phone…").frame(maxWidth: .infinity).padding(40)
                    }
                    Spacer(minLength: 90)
                }
                .padding(18)
                .readableWidth()
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Insights")
            .task(id: "\(days)-\(model.dataVersion)") { await load() }
            .refreshable { await load() }
            .sheet(isPresented: $showReport) { ReportBuilder() }
            .sheet(isPresented: $showAI) { AISummarySheet(days: days, bundle: bundle) }
        }
    }

    private func load() async {
        loading = true
        bundle = await model.computeInsights(days: days)
        if seriesKey == nil { seriesKey = bundle?.series.first?.key }
        loading = false
    }

    private func pct(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "—" }

    private func summaryCards(_ b: InsightBundle) -> some View {
        HStack(spacing: 12) {
            stat(pct(b.overall.rate), "taken", Theme.mint)
            stat(pct(b.overall.onTimeRate), "on time", Theme.sky)
            stat("\(b.streak)", b.streak == 1 ? "day streak" : "day streak", Theme.sun)
        }
    }

    private func stat(_ value: String, _ label: String, _ tint: Theme.Tint) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.wb(.title, .heavy)).foregroundStyle(tint.ink).minimumScaleFactor(0.6).lineLimit(1)
            Text(label).font(.wb(.caption, .semibold)).foregroundStyle(tint.ink)
        }
        .frame(maxWidth: .infinity, minHeight: 80)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(tint.fill))
        .accessibilityElement(children: .combine)
    }

    private func adherenceChart(_ b: InsightBundle) -> some View {
        let points = b.daily.compactMap { d, s in s.rate.map { (d.startDate(in: model.calendar), $0) } }.sorted { $0.0 < $1.0 }
        return WBCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Doses taken each day")
                if points.isEmpty {
                    Text("No scheduled doses in this period.").foregroundStyle(Theme.muted)
                } else {
                    Chart(points, id: \.0) { p in
                        BarMark(x: .value("Day", p.0, unit: .day), y: .value("Taken", p.1 * 100))
                            .foregroundStyle(p.1 >= 0.8 ? Theme.success : p.1 >= 0.5 ? Color.orange : Theme.primary)
                            .cornerRadius(4)
                    }
                    .chartYScale(domain: 0...100)
                    .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%") } } }
                    .frame(height: 180)
                    .accessibilityLabel("Daily adherence chart, average \(pct(b.overall.rate))")
                }
            }
        }
    }

    private func dayPartChart(_ b: InsightBundle) -> some View {
        let parts = AdherenceEngine.DayPart.allCases.compactMap { p in b.byDayPart[p].flatMap { s in s.rate.map { (p.displayName, $0, s.resolved) } } }
        let weekdays = (1...7).compactMap { w in b.byWeekday[w].flatMap { s in s.rate.map { (Weekday.shortName(w) ?? "\(w)", $0) } } }
        return WBCard {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "When doses get missed")
                if !parts.isEmpty {
                    Chart(parts, id: \.0) { p in
                        BarMark(x: .value("Taken", p.1 * 100), y: .value("Time of day", p.0))
                            .foregroundStyle(Theme.blue).cornerRadius(4)
                            .annotation(position: .trailing) { Text("\(Int((p.1 * 100).rounded()))%").font(.wb(.caption, .bold)) }
                    }
                    .chartXScale(domain: 0...110)
                    .chartXAxis(.hidden)
                    .frame(height: CGFloat(parts.count) * 36 + 10)
                }
                if weekdays.count > 1 {
                    Chart(weekdays, id: \.0) { w in
                        BarMark(x: .value("Day", w.0), y: .value("Taken", w.1 * 100)).foregroundStyle(Theme.grape.ink).cornerRadius(4)
                    }
                    .chartYScale(domain: 0...100)
                    .frame(height: 140)
                }
            }
        }
    }

    private func seriesChart(_ b: InsightBundle) -> some View {
        let series = b.series.first { $0.key == seriesKey } ?? b.series[0]
        let points = series.values.map { ($0.key.startDate(in: model.calendar), $0.value) }.sorted { $0.0 < $1.0 }
        return WBCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: "How you've been")
                    Picker("Measure", selection: Binding(get: { series.key }, set: { seriesKey = $0 })) {
                        ForEach(b.series, id: \.key) { s in Text(s.name).tag(s.key) }
                    }
                    .pickerStyle(.menu)
                }
                Chart(points, id: \.0) { p in
                    LineMark(x: .value("Day", p.0, unit: .day), y: .value(series.name, p.1)).foregroundStyle(Theme.primary).interpolationMethod(.monotone)
                    PointMark(x: .value("Day", p.0, unit: .day), y: .value(series.name, p.1)).foregroundStyle(Theme.primary)
                }
                .frame(height: 160)
                if series.key.hasPrefix("hk.") {
                    Text("From Apple Health. Read on this device only; never uploaded.").font(.wb(.footnote)).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    @ViewBuilder private func findings(_ b: InsightBundle) -> some View {
        SectionHeader(title: "Patterns", trailing: "\(b.insights.count)")
        if b.insights.isEmpty {
            Text("No clear patterns yet. That's normal: we only show a pattern when there's enough data to be reasonably confident.")
                .font(.wb(.body)).foregroundStyle(Theme.muted)
        }
        ForEach(b.insights) { i in InsightCard(insight: i) }
        Text("Patterns show things that happened together, not what caused them. Talk to your clinician before changing how you take any medicine.")
            .font(.wb(.footnote)).foregroundStyle(Theme.muted)
    }
}

struct InsightCard: View {
    let insight: Insight
    @State private var expanded = false

    var body: some View {
        WBCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Tag(text: kindLabel, tint: insight.kind == .association ? Theme.grape : Theme.sky)
                    if let s = insight.strength { Tag(text: "\(s.rawValue.capitalized) link", tint: Theme.sand) }
                    Spacer()
                }
                Text(insight.title).font(.wb(.headline, .bold)).foregroundStyle(Theme.text)
                Text(insight.detail).font(.wb(.body)).foregroundStyle(Theme.text)
                DisclosureGroup("How sure is this?", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Based on \(insight.sampleSize) days.")
                        if let q = insight.qValue { Text("Adjusted p-value (false discovery rate): \(String(format: "%.3f", q)).") }
                        else if let p = insight.pValue { Text("p-value: \(String(format: "%.3f", p)).") }
                        if let d = insight.effectSize { Text("Effect size: \(String(format: "%.2f", d)).") }
                        ForEach(insight.caveats, id: \.self) { Text("• \($0)") }
                    }
                    .font(.wb(.footnote)).foregroundStyle(Theme.muted).padding(.top, 4)
                }
                .font(.wb(.subheadline, .semibold))
            }
        }
    }

    private var kindLabel: String {
        switch insight.kind {
        case .adherenceTrend: return "Trend"
        case .adherencePattern: return "Pattern"
        case .association: return "Association"
        }
    }
}

/// Optional AI wording of the on-device statistics. Requires explicit consent; sends only
/// aggregated numbers (no notes, no names of symptoms typed as free text, no Apple Health samples).
struct AISummarySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let days: Int
    let bundle: InsightBundle?
    @State private var summary: AISummary?
    @State private var error: String?
    @State private var loading = false
    @State private var showPreview = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.serverStatus?.ai_available == false {
                        StatusBanner(kind: .info, text: "AI summaries aren't set up on the server. Your statistics and charts work without them.")
                    }
                    if !model.client.isSignedIn {
                        StatusBanner(kind: .info, text: "Sign in under Profile to use AI summaries.")
                    } else if !model.settings.hasAIConsent {
                        consent
                    } else if let s = summary {
                        result(s)
                    } else if loading {
                        ProgressView("Writing your summary…").frame(maxWidth: .infinity).padding(30)
                    } else {
                        if let error { StatusBanner(kind: .error, text: error) }
                        Text("Pillpack will send the aggregated numbers from the last \(days) days to OpenAI and turn them into plain words.")
                            .font(.wb(.body))
                        Button("Preview what's sent") { showPreview.toggle() }.font(.wb(.subheadline, .semibold)).frame(minHeight: 44)
                        if showPreview, let b = bundle { previewText(b) }
                        Button("Write summary") { Task { await run() } }
                            .buttonStyle(ChunkyButtonStyle.primary)
                            .disabled(bundle == nil || model.serverStatus?.ai_available == false)
                    }
                }
                .padding(18)
                .readableWidth()
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("AI summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private var consent: some View {
        WBCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Before you turn this on").font(.wb(.title3, .bold))
                Text("• Pillpack sends only summary numbers (rates, averages, counts and the medicine names on your list) to an AI service run by OpenAI, through Pillpack's server.")
                Text("• Your notes, journal text and Apple Health samples are never sent.")
                Text("• Requests ask OpenAI not to store the result. OpenAI may keep request data for a limited time under its API data policy.")
                Text("• The summary is not medical advice and may be wrong. Every number in it comes from your own statistics.")
                Text("• You can turn this off at any time in Profile → Privacy.")
                Button("I agree, turn on AI summaries") {
                    model.settings.aiConsentVersion = AppSettings.aiPolicyVersion
                    model.repo.recordConsent(kind: "ai_insights", granted: true, version: AppSettings.aiPolicyVersion)
                    model.changed()
                }
                .buttonStyle(ChunkyButtonStyle.primary)
                .accessibilityIdentifier("ai.consent")
            }
            .font(.wb(.callout))
        }
    }

    private func previewText(_ b: InsightBundle) -> some View {
        let data = (try? JSONSerialization.data(withJSONObject: model.aiStats(b), options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return Text(String(decoding: data, as: UTF8.self)).font(.system(.caption, design: .monospaced))
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.sunken))
            .textSelection(.enabled)
    }

    private func result(_ s: AISummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Tag(text: "Written by AI from your statistics", tint: Theme.grape, systemImage: "sparkles")
            Text(s.title).font(.wb(.title2, .heavy))
            Text(s.summary).font(.wb(.body))
            if !s.highlights.isEmpty {
                SectionHeader(title: "Highlights")
                ForEach(s.highlights, id: \.self) { Text("• \($0)") }
            }
            if !s.questions_for_clinician.isEmpty {
                SectionHeader(title: "Questions for your clinician")
                ForEach(s.questions_for_clinician, id: \.self) { Text("• \($0)") }
            }
            ForEach(s.caveats, id: \.self) { Text($0).font(.wb(.footnote)).foregroundStyle(Theme.muted) }
            ShareLink(item: "\(s.title)\n\n\(s.summary)\n\n" + s.questions_for_clinician.map { "• \($0)" }.joined(separator: "\n")) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .frame(minHeight: 44)
        }
    }

    private func run() async {
        guard let b = bundle else { return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            summary = try await model.drugs.aiSummary(stats: model.aiStats(b), kind: days <= 7 ? "weekly_summary" : "monthly_summary",
                                                      consentVersion: AppSettings.aiPolicyVersion)
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "The summary couldn't be written. Your statistics are unaffected."
        }
    }
}

/// Builds a PDF for a clinician: choose what to include, preview, share or print.
struct ReportBuilder: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var options = ReportOptions()
    @State private var pdfURL: URL?
    @State private var building = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Period") {
                    Picker("Covering", selection: $options.days) {
                        Text("Last 7 days").tag(7); Text("Last 30 days").tag(30); Text("Last 90 days").tag(90)
                    }
                    TextField("Name on report (optional)", text: $options.personName)
                }
                Section("Include") {
                    Toggle("Medication list", isOn: $options.includeMedications)
                    Toggle("Adherence summary and chart", isOn: $options.includeAdherence)
                    Toggle("Every dose (detailed log)", isOn: $options.includeDoseLog)
                    Toggle("Supply levels", isOn: $options.includeInventory)
                    Toggle("Journal and symptoms", isOn: $options.includeJournal)
                    Toggle("Patterns found", isOn: $options.includeInsights)
                    Toggle("Private notes", isOn: $options.includeNotes)
                }
                Section {
                    Button(building ? "Building…" : "Create PDF") { Task { await build() } }
                        .disabled(building)
                        .accessibilityIdentifier("report.create")
                    if let url = pdfURL {
                        ShareLink(item: url) { Label("Share or save", systemImage: "square.and.arrow.up") }
                        Button { print(url) } label: { Label("Print", systemImage: "printer") }
                    }
                } footer: {
                    Text("The PDF is made on your phone. It's only shared if you choose to.")
                }
            }
            .navigationTitle("Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .onChange(of: options) { pdfURL = nil }
        }
    }

    private func build() async {
        building = true
        defer { building = false }
        let data = ReportRenderer.render(await model.buildReport(options))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pillpack report.pdf")
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            pdfURL = url
            Haptics.success()
        } catch {
            model.show("Couldn't create the PDF", style: .error)
        }
    }

    private func print(_ url: URL) {
        let pc = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = "Pillpack report"
        info.outputType = .general
        pc.printInfo = info
        pc.printingItem = url
        pc.present(animated: true)
    }
}
