import SwiftUI

/// Three calm screens: what Pillpack is, privacy, reminders. Everything can be changed later.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var page = 0
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                welcome.tag(0)
                privacy.tag(1)
                reminders.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            Button(page < 2 ? "Continue" : "Get started") {
                if page < 2 { withAnimation { page += 1 } } else { Task { await finish() } }
            }
            .buttonStyle(ChunkyButtonStyle.primary)
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
            .accessibilityIdentifier("onboarding.next")
        }
        .background(Theme.background.ignoresSafeArea())
    }

    private func pageLayout<C: View>(_ icon: String, _ tint: Theme.Tint, _ title: String, @ViewBuilder content: () -> C) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                IconBadge(systemImage: icon, tint: tint, size: 76).padding(.top, 40)
                Text(title).font(.wb(.largeTitle, .heavy)).foregroundStyle(Theme.text)
                content()
            }
            .font(.wb(.body))
            .foregroundStyle(Theme.text)
            .padding(24)
            .readableWidth()
        }
    }

    private var welcome: some View {
        pageLayout("pills.fill", Theme.pink, "Hi, I'm Pillpack") {
            Text("A calm place for your medicines, vitamins and how you feel.")
            bullet("checkmark.circle.fill", "One tap to log a dose, from the app, a widget or a notification.")
            bullet("shippingbox.fill", "A heads-up before you run out.")
            bullet("chart.bar.fill", "Patterns you can take to your next appointment.")
            BorderedField(title: "What should we call you? (optional)", text: $name, autocapitalization: .words)
        }
    }

    private var privacy: some View {
        pageLayout("lock.fill", Theme.mint, "Private by default") {
            bullet("iphone", "Everything stays on this iPhone. No account needed.")
            bullet("icloud", "Cloud backup and sync are optional, and you can delete it all at any time.")
            bullet("heart.text.square", "Apple Health data is read on your phone and never uploaded.")
            bullet("sparkles", "AI summaries are off unless you turn them on.")
            Text("Pillpack is an organiser, not medical advice. Always follow your prescriber and pharmacist.")
                .font(.wb(.footnote)).foregroundStyle(Theme.muted)
        }
    }

    private var reminders: some View {
        pageLayout("bell.badge.fill", Theme.sun, "Gentle reminders") {
            Text("Pillpack can remind you when a dose is due, check in once if you haven't logged it, and let you know when supplies run low.")
            bullet("hand.tap.fill", "Mark Taken, Snooze or Skip right from the notification.")
            bullet("moon.fill", "Reminders follow Focus and Do Not Disturb.")
            Text("We'll ask for permission next. You can change this any time in Profile.")
                .font(.wb(.footnote)).foregroundStyle(Theme.muted)
        }
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.primaryInk).frame(width: 26).accessibilityHidden(true)
            Text(text)
        }
    }

    private func finish() async {
        model.settings.displayName = name.trimmingCharacters(in: .whitespaces)
        if !model.isUITest { await model.notifications.requestAuthorization() }
        model.settings.hasOnboarded = true
        model.changed(sync: false)
    }
}
