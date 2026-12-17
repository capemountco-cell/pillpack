import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var showAddMenu = false
    @State private var showPRN = false

    var body: some View {
        @Bindable var model = model
        Group {
            if model.settings.hasOnboarded {
                tabs
            } else {
                OnboardingView()
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .overlay(alignment: .top) { ToastView() }
    }

    private var tabs: some View {
        @Bindable var model = model
        return TabView(selection: $model.selectedTab) {
            TodayView().tag(AppTab.today).toolbar(.hidden, for: .tabBar)
            MedicationsView().tag(AppTab.medications).toolbar(.hidden, for: .tabBar)
            JournalView().tag(AppTab.journal).toolbar(.hidden, for: .tabBar)
            InsightsView().tag(AppTab.insights).toolbar(.hidden, for: .tabBar)
            ProfileView().tag(AppTab.profile).toolbar(.hidden, for: .tabBar)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomBar(selection: $model.selectedTab) { showAddMenu = true }
        }
        .sheet(isPresented: $showAddMenu) {
            AddMenuSheet { choice in
                showAddMenu = false
                // Let the menu finish dismissing before presenting the next sheet.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    switch choice {
                    case .medication: model.showAddMedication = true
                    case .prn: showPRN = true
                    case .journal: model.showAddJournal = true
                    }
                }
            }
            .presentationDetents([.height(330)])
            .presentationCornerRadius(Theme.dialogRadius)
        }
        .sheet(isPresented: $model.showAddMedication) { AddMedicationFlow() }
        .sheet(isPresented: $model.showAddJournal) { JournalEditor(entry: nil) }
        .sheet(isPresented: $showPRN) { PRNLogSheet() }
    }
}

private struct BottomBar: View {
    @Binding var selection: AppTab
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            item(.today, "Today", "sun.max.fill", Theme.sun)
            item(.medications, "Meds", "pills.fill", Theme.pink)
            Button(action: { Haptics.tap(); onAdd() }) {
                Image(systemName: "plus").font(.system(size: 26, weight: .heavy))
            }
            .buttonStyle(ChunkyButtonStyle(radius: 22, depth: 6, fullWidth: false, height: 60))
            .frame(width: 72)
            .offset(y: -18)
            .accessibilityLabel("Add")
            .accessibilityHint("Add a medication, log an as-needed dose or write a journal entry")
            .accessibilityIdentifier("addButton")
            item(.journal, "Journal", "book.closed.fill", Theme.grape)
            item(.insights, "Insights", "chart.bar.fill", Theme.sky)
            item(.profile, "Profile", "person.crop.circle.fill", Theme.mint)
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity)
        .glassBackground(cornerRadius: 0)
        .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    }

    private func item(_ tab: AppTab, _ title: String, _ icon: String, _ tint: Theme.Tint) -> some View {
        let active = selection == tab
        return Button {
            Haptics.tap()
            selection = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .bold))
                    .frame(width: 52, height: 30)
                    .background(Capsule().fill(active ? tint.fill : Color.clear))
                Text(title).font(.wb(.caption2, .bold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(active ? tint.ink : Theme.muted)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
        .accessibilityIdentifier("tab.\(title.lowercased())")
    }
}

private enum AddChoice { case medication, prn, journal }

private struct AddMenuSheet: View {
    let onChoose: (AddChoice) -> Void

    var body: some View {
        VStack(spacing: 12) {
            SheetHandle()
            Text("Add").font(.wb(.title2, .bold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
            row("Add a medication", "Search, scan a barcode or a label", "pills.fill", Theme.pink, .medication, "add.medication")
            row("Log an as-needed dose", "For pain relief, inhalers and other PRN medicines", "hand.tap.fill", Theme.sun, .prn, "add.prn")
            row("Journal entry", "Mood, symptoms, side effects, notes", "book.closed.fill", Theme.grape, .journal, "add.journal")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .background(Theme.background.ignoresSafeArea())
    }

    private func row(_ title: String, _ subtitle: String, _ icon: String, _ tint: Theme.Tint, _ choice: AddChoice, _ id: String) -> some View {
        Button { onChoose(choice) } label: {
            HStack(spacing: 14) {
                IconBadge(systemImage: icon, tint: tint, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.wb(.headline, .bold)).foregroundStyle(Theme.text)
                    Text(subtitle).font(.wb(.subheadline)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.muted).accessibilityHidden(true)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.border, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 10) {
                Image(systemName: toast.style == .error ? "exclamationmark.circle.fill" : toast.style == .info ? "info.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(toast.style == .error ? Theme.danger : toast.style == .info ? Theme.blue : Theme.success)
                Text(toast.message).font(.wb(.subheadline, .semibold)).foregroundStyle(Theme.text).lineLimit(2)
                Spacer(minLength: 4)
                if let undo = toast.undo {
                    Button("Undo") { undo(); model.toast = nil }
                        .font(.wb(.subheadline, .bold))
                        .foregroundStyle(Theme.primaryInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("toast.undo")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .glassBackground(cornerRadius: 22)
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.border, lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .transition(.move(edge: .top).combined(with: .opacity))
            .id(toast.id)
            .task(id: toast.id) {
                UIAccessibility.post(notification: .announcement, argument: toast.message)
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                withAnimation { if model.toast?.id == toast.id { model.toast = nil } }
            }
            .accessibilityElement(children: .contain)
        }
    }
}
