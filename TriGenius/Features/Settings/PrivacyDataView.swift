import SwiftUI

/// Settings sub-page for the controls App Review expects — the privacy policy, a medical
/// disclaimer, full data export and deletion — and the athlete's feedback.
struct PrivacyDataView: View {
    let brain: CoachBrain
    @ObservedObject var settings: AppSettings
    @ObservedObject var memory: CoachMemory
    let onBackendChanged: () -> Void

    @State private var showClearDataConfirm = false
    @State private var dataExport: ExportFile?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    FeedbackView(athleteName: memory.userProfile.name)
                } label: {
                    LabeledContent {
                        Text(feedbackValue)
                    } label: {
                        Label("Feedback", systemImage: "hand.thumbsup")
                    }
                }
                Link(destination: URL(string: Self.privacyPolicyURL)!) {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
            } footer: {
                Text("TriGenius is not a medical device. Its coaching is informational only — always consult a doctor before making training or health decisions.")
            }

            Section {
                Button {
                    dataExport = exportData()
                } label: {
                    Label("Export my data", systemImage: "square.and.arrow.up")
                }
                .sheet(item: $dataExport) { file in ShareSheet(items: file.urls) }
                Button(role: .destructive) {
                    showClearDataConfirm = true
                } label: {
                    Label("Delete all my data", systemImage: "trash")
                }
                .alert("Delete all my data?", isPresented: $showClearDataConfirm) {
                    Button("Delete everything", role: .destructive) {
                        Task { await deleteAllData() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Removes all synced workouts, performance metrics, scheduled workouts and your workout library (locally and from your iCloud sync), your coach chat, reports, ratings, pain check-ins and reminders, resets your athlete profile, and signs out of Garmin. The app then starts with its setup. This cannot be undone.")
                }
            }
        }
        .navigationTitle("Privacy & Data")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var feedbackValue: String {
        let count = ReplyRatingStore.shared.ids.count
        return count == 1 ? "1 rating" : "\(count) ratings"
    }

    /// Full user-data erase (Guideline 5.1.1-v): every piece of personal data and every
    /// consent, so every store that holds some belongs here — the CloudKit-mirrored ones, the device-local files, the caches
    /// and the widget's snapshot. Revoking cloud-AI consent reverts the coach to
    /// on-device. Settings in UserDefaults are kept; the setup starts again.
    private func deleteAllData() async {
        TrainingDataStore.shared.deleteTrainingAndATP()
        DataSyncCoordinator.shared.resetSyncState()
        memory.reset()
        LiveStrengthController.shared.close()
        brain.reset()
        CoachDebugLog.shared.clear()
        ReportStore.shared.deleteAll()
        ReplyRatingStore.shared.deleteAll()
        PainReportStore.shared.deleteAll()
        ReminderStore.shared.deleteAll()
        await ReminderScheduler.shared.reconcile()
        StreamCaches.clear()
        TrainingDataStore.shared.builtCoachDatabase = nil
        DashboardInsight.clearCache()
        WeeklyTargetSnapshotWriter.delete()
        WeekPlanner.deleteAll()
        MarkerMilestoneStore.shared.deleteAll()
        IgnoredWorkouts.clearAll()
        await GarminAuth.shared.logout()
        settings.garminEmail = ""
        settings.openRouterAPIKey = ""
        settings.cloudAIConsent = false
        settings.selectedBackend = .appleIntelligence
        onBackendChanged()
        UserDefaults.standard.set(false, forKey: SetupView.doneKey)
    }

    /// The store and this app's UserDefaults: the estimate opt-ins and the LT-pace fraction
    /// live there, so the store alone does not reproduce the athlete's thresholds.
    private func exportData() -> ExportFile? {
        let settingsURL = FileManager.default.temporaryDirectory.appendingPathComponent("TriGenius-settings.plist")
        guard let store = TrainingDataStore.shared.exportCopy(),
              let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ""),
              let plist = try? PropertyListSerialization.data(fromPropertyList: domain, format: .xml, options: 0),
              (try? plist.write(to: settingsURL, options: .atomic)) != nil else { return nil }
        return ExportFile(urls: [store, settingsURL])
    }

    static let privacyPolicyURL = "https://trigenius.narica.net/privacy"
}
