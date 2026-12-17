import AppIntents
import SwiftUI
import WidgetKit

@main
struct PillpackWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextDoseWidget()
        LockScreenDoseWidget()
    }
}

struct DoseEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot

    var today: [WidgetSnapshot.Dose] { snapshot.doses(on: date) }
    var next: WidgetSnapshot.Dose? { snapshot.nextPending(after: date) }
    var takenCount: Int { today.filter { $0.status == "taken" }.count }
    var isStale: Bool { snapshot.generatedAt == .distantPast || snapshot.generatedAt.timeIntervalSince1970 == 0 }

    func name(_ d: WidgetSnapshot.Dose) -> String { snapshot.hideNames ? "Medication" : d.name }
}

struct DoseProvider: TimelineProvider {
    func placeholder(in context: Context) -> DoseEntry { DoseEntry(date: Date(), snapshot: .preview) }

    func getSnapshot(in context: Context, completion: @escaping (DoseEntry) -> Void) {
        completion(DoseEntry(date: Date(), snapshot: context.isPreview ? .preview : WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DoseEntry>) -> Void) {
        let snap = WidgetSnapshot.load()
        let now = Date()
        // A new entry at each upcoming dose time (so "due" appears on time) and at midnight.
        var dates = [now]
        dates += snap.doses.map(\.scheduledAt).filter { $0 > now && $0 < now.addingTimeInterval(86_400) }
        if let midnight = Calendar.current.nextDate(after: now, matching: DateComponents(hour: 0, minute: 1), matchingPolicy: .nextTime) {
            dates.append(midnight)
        }
        let entries = Array(Set(dates)).sorted().prefix(30).map { DoseEntry(date: $0, snapshot: snap) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3 * 3600))))
    }
}

extension WidgetSnapshot {
    static var preview: WidgetSnapshot {
        let now = Date()
        return WidgetSnapshot(generatedAt: now, doses: [
            .init(id: UUID(), medicationID: UUID(), name: "Sertraline", detail: "50 mg · 1 tablet", scheduledAt: now.addingTimeInterval(-600),
                  status: "pending", colorHex: "#8FC9F0", form: "tablet", shape: "oval"),
            .init(id: UUID(), medicationID: UUID(), name: "Vitamin D", detail: "1000 IU", scheduledAt: now.addingTimeInterval(-7200),
                  status: "taken", colorHex: "#F7C873", form: "softgel", shape: "oval"),
        ], lowStockNames: [], hideNames: false)
    }
}

// MARK: - Home Screen

struct NextDoseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextDose", provider: DoseProvider()) { entry in
            NextDoseView(entry: entry)
                .containerBackground(Theme.background, for: .widget)
        }
        .configurationDisplayName("Next dose")
        .description("See what's due and mark it taken.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct NextDoseView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DoseEntry

    var body: some View {
        switch family {
        case .systemMedium: medium
        default: small
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Image(systemName: "pills.fill").foregroundStyle(Theme.primary)
            Text("\(entry.takenCount)/\(entry.today.count) today").font(.wb(.caption, .bold)).foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder private var small: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            Spacer(minLength: 0)
            if let d = entry.next {
                Text(entry.name(d)).font(.wb(.headline, .heavy)).foregroundStyle(Theme.text).lineLimit(2)
                Text(dueText(d)).font(.wb(.caption, .semibold)).foregroundStyle(d.scheduledAt <= entry.date ? Theme.primaryInk : Theme.muted)
                Button(intent: LogDoseIntent(slotID: d.id, medicationID: d.medicationID, scheduledAt: d.scheduledAt)) {
                    Label("Taken", systemImage: "checkmark").font(.wb(.caption, .bold)).frame(maxWidth: .infinity)
                }
                .tint(Theme.success)
            } else {
                allDone
            }
        }
    }

    @ViewBuilder private var medium: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            let pending = entry.today.filter { $0.status == "pending" }.prefix(3)
            if pending.isEmpty {
                Spacer(minLength: 0)
                allDone
                Spacer(minLength: 0)
            } else {
                ForEach(Array(pending)) { d in
                    HStack(spacing: 8) {
                        PillView(form: MedicationForm(rawValue: d.form) ?? .tablet, shape: PillShape(rawValue: d.shape) ?? .round, colorHex: d.colorHex, size: 26)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(entry.name(d)).font(.wb(.subheadline, .bold)).foregroundStyle(Theme.text).lineLimit(1)
                            Text(dueText(d)).font(.wb(.caption2)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button(intent: LogDoseIntent(slotID: d.id, medicationID: d.medicationID, scheduledAt: d.scheduledAt)) {
                            Image(systemName: "checkmark").font(.body.weight(.bold))
                        }
                        .tint(Theme.success)
                        .accessibilityLabel("Mark \(entry.name(d)) taken")
                    }
                }
                Spacer(minLength: 0)
            }
            if !entry.snapshot.lowStockNames.isEmpty {
                Label("Running low: \(entry.snapshot.hideNames ? "\(entry.snapshot.lowStockNames.count) medicines" : entry.snapshot.lowStockNames.joined(separator: ", "))",
                      systemImage: "shippingbox").font(.wb(.caption2, .semibold)).foregroundStyle(Theme.primaryInk).lineLimit(1)
            }
        }
    }

    private var allDone: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: "checkmark.seal.fill").font(.title2).foregroundStyle(Theme.success)
            Text(entry.today.isEmpty ? "Nothing scheduled" : "All done for now").font(.wb(.subheadline, .bold)).foregroundStyle(Theme.text)
        }
    }

    private func dueText(_ d: WidgetSnapshot.Dose) -> String {
        let t = d.scheduledAt.formatted(date: .omitted, time: .shortened)
        return d.scheduledAt <= entry.date ? "Due \(t)" : t
    }
}

// MARK: - Lock Screen

struct LockScreenDoseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LockScreenDose", provider: DoseProvider()) { entry in
            LockScreenView(entry: entry).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Doses")
        .description("Progress and your next dose.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct LockScreenView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DoseEntry

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: Double(entry.takenCount), in: 0...Double(max(entry.today.count, 1))) {
                Image(systemName: "pills.fill")
            } currentValueLabel: {
                Text("\(entry.takenCount)")
            }
            .gaugeStyle(.accessoryCircular)
        case .accessoryInline:
            if let d = entry.next {
                Text("\(entry.name(d)) \(d.scheduledAt.formatted(date: .omitted, time: .shortened))")
            } else {
                Text("All doses done")
            }
        default:
            VStack(alignment: .leading) {
                if let d = entry.next {
                    Text(entry.name(d)).font(.headline).widgetAccentable()
                    Text(d.scheduledAt.formatted(date: .omitted, time: .shortened))
                    Button(intent: LogDoseIntent(slotID: d.id, medicationID: d.medicationID, scheduledAt: d.scheduledAt)) {
                        Text("Mark taken")
                    }
                } else {
                    Text("All done").font(.headline)
                    Text("\(entry.takenCount) of \(entry.today.count) taken")
                }
            }
        }
    }
}
