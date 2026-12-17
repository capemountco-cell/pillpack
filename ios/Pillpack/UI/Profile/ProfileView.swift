import AuthenticationServices
import CryptoKit
import SwiftUI
import UserNotifications

struct ProfileView: View {
    @Environment(AppModel.self) private var model
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var showAuth = false
    @State private var showDelete = false
    @State private var exportURL: URL?
    @State private var cloudExportURL: URL?
    @State private var working = false

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    TextField("Your name (for reports)", text: $settings.displayName)
                }

                Section {
                    if model.client.isSignedIn {
                        LabeledContent("Signed in", value: model.client.auth?.email ?? "Apple ID")
                        Toggle("Back up and sync", isOn: $settings.cloudSyncEnabled)
                            .onChange(of: settings.cloudSyncEnabled) { _, on in
                                model.repo.recordConsent(kind: "cloud_sync", granted: on, version: "2026-12-sync-1")
                                if on { Task { await model.sync.syncNow() } }
                            }
                        syncStatus
                        Button("Sign out") {
                            Task {
                                settings.cloudSyncEnabled = false
                                await model.client.signOut()
                            }
                        }
                    } else {
                        Text("Pillpack works fully offline. Sign in only if you want an encrypted-in-transit backup and sync between devices.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Sign in or create account") { showAuth = true }
                            .accessibilityIdentifier("profile.signin")
                    }
                } header: { Text("Account and sync") }

                Section {
                    LabeledContent("Notifications", value: statusText)
                    if notificationStatus == .denied {
                        Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
                    } else if notificationStatus == .notDetermined {
                        Button("Turn on reminders") { Task { await model.notifications.requestAuthorization(); await refresh(); model.changed(sync: false) } }
                    }
                    Toggle("Hide medicine names on the Lock Screen", isOn: $settings.hideNamesInNotifications)
                        .onChange(of: settings.hideNamesInNotifications) { model.changed(sync: false) }
                    Stepper("Count as missed after \(Int(settings.missedAfterHours)) h", value: $settings.missedAfterHours, in: 1...12, step: 1)
                        .onChange(of: settings.missedAfterHours) { model.changed(sync: false) }
                    Picker("Refill reminders at", selection: $settings.refillReminderHour) {
                        ForEach(7..<22) { h in Text(AppModel.timeString(DoseTime(hour: h, minute: 0))).tag(h) }
                    }
                    .onChange(of: settings.refillReminderHour) { model.changed(sync: false) }
                } header: { Text("Reminders") } footer: {
                    Text("Reminders are standard notifications. They respect Focus and Do Not Disturb, and iOS may delay them in Low Power Mode. Pillpack keeps the next 7 days scheduled; open the app at least weekly.")
                }

                Section {
                    Toggle("Use Apple Health in Insights", isOn: $settings.healthKitEnabled)
                        .disabled(!model.health.isAvailable)
                        .onChange(of: settings.healthKitEnabled) { _, on in
                            if on { Task { _ = await model.health.requestAccess() } }
                            model.repo.recordConsent(kind: "health_kit_read", granted: on, version: "2026-12-hk-1")
                        }
                } header: { Text("Apple Health") } footer: {
                    Text("Read-only: sleep, steps, resting heart rate, HRV and mindful minutes. Health data is read on this iPhone and never uploaded.")
                }

                Section {
                    Toggle("AI summaries (OpenAI)", isOn: Binding(get: { settings.hasAIConsent }, set: { on in
                        settings.aiConsentVersion = on ? AppSettings.aiPolicyVersion : nil
                        model.repo.recordConsent(kind: "ai_insights", granted: on, version: AppSettings.aiPolicyVersion)
                        model.changed()
                    }))
                    Button { exportURL = model.exportDosesCSV() } label: { Label("Export doses (CSV)", systemImage: "tablecells") }
                    Button { exportURL = model.exportAllJSON() } label: { Label("Export everything (JSON)", systemImage: "doc.text") }
                    if let url = exportURL {
                        ShareLink(item: url) { Label("Share \(url.lastPathComponent)", systemImage: "square.and.arrow.up") }
                    }
                    if model.client.isSignedIn {
                        Button { Task { await cloudExport() } } label: { Label("Download my cloud data", systemImage: "icloud.and.arrow.down") }
                            .disabled(working)
                        if let url = cloudExportURL { ShareLink(item: url) { Label("Share cloud export", systemImage: "square.and.arrow.up") } }
                    }
                    Button("Delete all my data", role: .destructive) { showDelete = true }
                        .accessibilityIdentifier("profile.delete")
                } header: { Text("Privacy and your data") } footer: {
                    Text("Data on this iPhone is encrypted by iOS when your phone is locked. AI summaries are off unless you turn them on, and send only summary numbers.")
                }

                Section("About") {
                    NavigationLink("Safety and limitations") { AboutView() }
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Profile")
            .task { await refresh() }
            .sheet(isPresented: $showAuth) { AuthSheet() }
            .sheet(isPresented: $showDelete) { DeleteDataSheet() }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 70) }
        }
    }

    @ViewBuilder private var syncStatus: some View {
        switch model.sync.state {
        case .disabled: Text("Sync is off").foregroundStyle(.secondary)
        case .idle(let last): Text(last.map { "Synced \($0.formatted(.relative(presentation: .named)))" } ?? "Waiting to sync").foregroundStyle(.secondary)
        case .syncing: HStack { ProgressView(); Text("Syncing…") }
        case .offline: Label("Offline. Changes are saved and will sync later.", systemImage: "wifi.slash").foregroundStyle(.secondary)
        case .failed(let m): Label(m, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        if !model.sync.lastRejections.isEmpty {
            Text("\(model.sync.lastRejections.count) change(s) were rejected by the server and kept on this device.").font(.footnote).foregroundStyle(.orange)
        }
        if model.client.isSignedIn && model.settings.cloudSyncEnabled {
            Button("Sync now") { Task { await model.sync.syncNow() } }
        }
    }

    private var statusText: String {
        switch notificationStatus {
        case .authorized: return "On"
        case .provisional, .ephemeral: return "Quiet"
        case .denied: return "Off in Settings"
        default: return "Not set up"
        }
    }

    private func refresh() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func cloudExport() async {
        working = true
        defer { working = false }
        do {
            let value: JSONValue = try await model.client.rpc("pillpack_export_my_data", [String: String]())
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("pillpack-cloud-export.json")
            try enc.encode(value).write(to: url, options: [.atomic, .completeFileProtection])
            cloudExportURL = url
        } catch {
            model.show((error as? LocalizedError)?.errorDescription ?? "Export failed", style: .error)
        }
    }
}

struct AuthSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var creating = false
    @State private var error: String?
    @State private var info: String?
    @State private var busy = false
    @State private var nonce = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !model.client.isConfigured { StatusBanner(kind: .warning, text: APIError.notConfigured.errorDescription ?? "") }
                    SignInWithAppleButton(.signIn) { req in
                        nonce = Self.randomNonce()
                        req.requestedScopes = [.email]
                        req.nonce = Self.sha256(nonce)
                    } onCompletion: { result in
                        Task { await apple(result) }
                    }
                    .signInWithAppleButtonStyle(.black)
                    .frame(height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))

                    Text("or use email").font(.wb(.footnote)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity)
                    BorderedField(title: "Email", text: $email, keyboard: .emailAddress, autocapitalization: .never)
                        .textContentType(.username)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Password").font(.wb(.subheadline, .semibold)).foregroundStyle(Theme.outline)
                        SecureField(creating ? "At least 8 characters" : "", text: $password)
                            .textContentType(creating ? .newPassword : .password)
                            .padding(.horizontal, 16).frame(minHeight: 56)
                            .background(RoundedRectangle(cornerRadius: Theme.controlRadius).fill(Theme.card))
                            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.border, lineWidth: 2))
                    }
                    if let error { StatusBanner(kind: .error, text: error) }
                    if let info { StatusBanner(kind: .success, text: info) }
                    Button(busy ? "Please wait…" : creating ? "Create account" : "Sign in") { Task { await submit() } }
                        .buttonStyle(ChunkyButtonStyle.primary)
                        .disabled(busy || !email.contains("@") || password.count < (creating ? 8 : 1))
                    HStack {
                        Button(creating ? "I have an account" : "Create an account") { creating.toggle(); error = nil }
                        Spacer()
                        if !creating { Button("Forgot password?") { Task { await reset() } }.disabled(!email.contains("@")) }
                    }
                    .font(.wb(.subheadline, .semibold)).frame(minHeight: 44)
                    Text("Your account is only used for backup and sync. Pillpack is not a HIPAA-covered service.")
                        .font(.wb(.footnote)).foregroundStyle(Theme.muted)
                }
                .padding(18)
                .readableWidth()
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(creating ? "Create account" : "Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func submit() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            if creating {
                let signedIn = try await model.client.signUp(email: email.trimmingCharacters(in: .whitespaces), password: password)
                if !signedIn { info = "Check your email to confirm your account, then sign in."; creating = false; return }
            } else {
                try await model.client.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password)
            }
            finish()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Sign-in failed."
        }
    }

    private func apple(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let data = cred.identityToken, let token = String(data: data, encoding: .utf8) else {
                error = "Apple didn't return a sign-in token."
                return
            }
            busy = true
            defer { busy = false }
            do {
                try await model.client.signInWithApple(idToken: token, nonce: nonce)
                finish()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "Sign in with Apple failed."
            }
        case .failure(let e):
            if (e as? ASAuthorizationError)?.code != .canceled {
                error = "Sign in with Apple isn't available. Sideloaded builds signed with a free Apple ID can't use it; use email instead."
            }
        }
    }

    private func reset() async {
        do {
            try await model.client.sendPasswordReset(email: email)
            info = "If that email has an account, a reset link is on its way."
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription
        }
    }

    private func finish() {
        model.settings.cloudSyncEnabled = true
        model.repo.recordConsent(kind: "cloud_sync", granted: true, version: "2026-12-sync-1")
        Task { await model.sync.syncNow() }
        model.show("Signed in. Sync is on.")
        dismiss()
    }

    static func randomNonce(length: Int = 32) -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var gen = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars[Int.random(in: 0..<chars.count, using: &gen)] })
    }

    static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct DeleteDataSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var deleteCloud = true
    @State private var deleteLogin = false
    @State private var confirmText = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This permanently deletes your medications, dose history, journal and reports from this iPhone.")
                    if model.client.isSignedIn {
                        Toggle("Also delete my cloud copy", isOn: $deleteCloud)
                        if deleteCloud { Toggle("And close my account", isOn: $deleteLogin) }
                    }
                }
                Section {
                    TextField("Type DELETE to confirm", text: $confirmText).textInputAutocapitalization(.characters)
                        .accessibilityIdentifier("delete.confirmText")
                    if let error { Text(error).foregroundStyle(.red) }
                    Button(busy ? "Deleting…" : "Delete everything", role: .destructive) { Task { await run() } }
                        .disabled(confirmText != "DELETE" || busy)
                        .accessibilityIdentifier("delete.confirm")
                } footer: {
                    Text("Export first if you want a copy. This can't be undone.")
                }
            }
            .navigationTitle("Delete data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func run() async {
        busy = true
        defer { busy = false }
        do {
            try await model.deleteEverything(deleteCloud: deleteCloud && model.client.isSignedIn, deleteLogin: deleteLogin)
            model.show("All data deleted", style: .info)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't delete cloud data. Nothing on this iPhone was removed."
        }
    }
}

struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WBCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pillpack is a personal organiser, not a medical device.").font(.wb(.headline, .bold))
                        Text("It doesn't diagnose, treat or give dosing advice. Always follow your prescriber's and pharmacist's instructions. In an emergency, call your local emergency number.")
                    }
                }
                WBCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Reminders").font(.wb(.headline, .bold))
                        Text("Notifications can be delayed or silenced by Focus, Low Power Mode, or if the phone is off. Don't rely on Pillpack alone for time-critical medicines.")
                    }
                }
                WBCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Drug information").font(.wb(.headline, .bold))
                        Text("Names and labels come from RxNorm (U.S. National Library of Medicine), openFDA and DailyMed (U.S. FDA). Pill identification and label-scan results are suggestions you must confirm. A full interaction check is shown only when a licensed screening service is configured; otherwise Pillpack says so.")
                    }
                }
                WBCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Insights and AI").font(.wb(.headline, .bold))
                        Text("Patterns are computed on your phone with standard statistics and show association, not cause. The optional AI summary (OpenAI) only rewords those numbers and can be wrong.")
                    }
                }
                WBCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Privacy").font(.wb(.headline, .bold))
                        Text("Your data stays on your iPhone unless you turn on sync. Pillpack doesn't claim HIPAA compliance and isn't a covered entity. Apple Health data is never uploaded.")
                    }
                }
            }
            .font(.wb(.body))
            .padding(18)
            .readableWidth()
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Safety and limitations")
    }
}
