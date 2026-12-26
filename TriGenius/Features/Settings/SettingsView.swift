import SwiftUI
import Combine
import UniformTypeIdentifiers

// MARK: - Settings View

/// The settings hub: each row names a sub-page and shows that page's current state,
/// so nothing is configured on the root itself.
struct SettingsView: View {
    let brain: CoachBrain
    @ObservedObject var settings: AppSettings
    @ObservedObject var memory: CoachMemory
    let onBackendChanged: () -> Void

    @ObservedObject private var reminders = ReminderStore.shared
    @State private var garminConnected = true
    @State private var calendarAccess = CalendarService.shared.accessState
    @State private var showClearDataConfirm = false
    @State private var showsTabBarEditor = false
    @Environment(\.hasMoreTab) private var hasMoreTab
    @State private var dataExport: ExportFile?
    #if DEBUG
    @State private var showClearDBConfirm = false
    @State private var showDeletePerfConfirm = false
    @State private var showDeleteMaxHRConfirm = false
    @State private var plannedTSSRecomputeCount: Int?
    #endif

    var body: some View {
        List {
            Section("Connect") {
                row("Connections", icon: "arrow.triangle.2.circlepath",
                    value: garminMissing ? "Garmin not connected"
                        : settings.readSources.map(\.displayName).sorted().joined(separator: " · "),
                    warning: garminMissing) {
                    ConnectionsView(settings: settings, onBackendChanged: onBackendChanged)
                }
                row("Calendar", icon: "calendar", value: calendarValue, warning: calendarAccess == .denied) {
                    CalendarSettingsView()
                }
            }

            Section("Athlete") {
                row("Profile", icon: "person", value: memory.userProfile.name ?? "Not set") {
                    AthleteProfileView(memory: memory)
                }
                row("Performance", icon: "gauge.with.dots.needle.67percent") {
                    PerformanceSettingsView(settings: settings)
                }
                row("Sports & targets", icon: "chart.pie", value: sportsValue) {
                    WeeklyTargetsView(memory: memory, settings: settings)
                }
                row("Strength profile", icon: "dumbbell",
                    value: memory.sportProgress.progress(for: "strength").strengthProfile.place?.label ?? "Set up") {
                    StrengthProfileView(memory: memory)
                }
            }

            Section {
                row("AI model", icon: "sparkles", value: aiModelIssue ?? settings.selectedBackend.displayName,
                    warning: aiModelIssue != nil) {
                    AIModelSettingsView(settings: settings, onBackendChanged: onBackendChanged)
                }
                row("Notifications", icon: "bell.badge", value: notificationsValue) {
                    NotificationSettingsView(settings: settings)
                }
                Toggle(isOn: $settings.fillsFreeDays) {
                    Label("Fill free days", systemImage: "calendar.badge.plus")
                }
            } header: {
                Text("Coach")
            } footer: {
                Text(settings.fillsFreeDays
                     ? "At the first launch of a day your coach plans the free days of the next 7 days. It never changes, moves or deletes a session. This sends your training data to your AI model, at most two requests a day."
                     : "Your coach asks before it plans your free days: the dashboard offers it under Up Next.")
            }

            Section {
                row("Dashboard layout", icon: "rectangle.grid.1x2") {
                    DashboardLayoutView(settings: settings)
                }
                if hasMoreTab {
                    Button { showsTabBarEditor = true } label: {
                        HStack {
                            Label { Text("Tab bar") } icon: {
                                Image(systemName: "dock.rectangle").foregroundStyle(Color.accentColor)
                            }
                            Spacer()
                            Chevron()
                        }
                        .contentShape(.rect)
                    }
                    .tint(.primary)
                }
                Toggle(isOn: $settings.gamification) {
                    Label("Gamification", systemImage: "flame")
                }
            } header: {
                Text("App")
            } footer: {
                Text("Gamification counts your weeks on plan, as a streak on the dashboard. Rest days and breaks never cost you anything.")
            }

            // Privacy & Data — user-facing controls Apple review expects: the
            // privacy policy, a medical disclaimer, and full data export and deletion.
            Section {
                Link(destination: URL(string: Self.privacyPolicyURL)!) {
                    Label("Privacy Policy", systemImage: "hand.raised")
                }
                row("Feedback", icon: "hand.thumbsup", value: feedbackValue) {
                    FeedbackView(athleteName: memory.userProfile.name)
                }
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
                    Text("Removes all synced workouts, performance metrics, scheduled workouts and your workout library (locally and from your iCloud sync), your coach chat, reports, ratings, pain check-ins and reminders, resets your athlete profile, and signs out of Garmin. This cannot be undone.")
                }
            } header: {
                Text("Privacy & Data")
            } footer: {
                Text("TriGenius is not a medical device. Its coaching is informational only — always consult a doctor before making training or health decisions.")
            }

            #if DEBUG
            // Developer section — DEBUG builds only, never shipped.
            Section {
                Toggle(isOn: $settings.debugMode) {
                    Label("Debug Mode", systemImage: "ladybug")
                }
                if settings.debugMode {
                    NavigationLink {
                        ReminderTestView()
                    } label: {
                        Label("Test Reminders", systemImage: "bell.badge.waveform")
                    }
                    NavigationLink {
                        ExerciseGalleryView()
                    } label: {
                        Label("Exercise Animations", systemImage: "figure.strengthtraining.traditional")
                    }
                    NavigationLink {
                        ToolDebugView(brain: brain)
                    } label: {
                        Label("Tool Runner", systemImage: "wrench.and.screwdriver")
                    }
                    NavigationLink {
                        PromptDebugView(title: "System Prompt",
                                        explanation: "The fully rendered system prompt for the current state, exactly as sent to the backend. Regenerated each time you open or refresh.") {
                            brain.debugSystemPrompt
                        }
                    } label: {
                        Label("System Prompt", systemImage: "text.alignleft")
                    }
                    NavigationLink {
                        PromptDebugView(title: "Dashboard Insight",
                                        explanation: "The full prompt that generates the one-line insight under the weekly rings on the Dashboard — system prompt plus the live training-state summary sent as the user message. Rebuilt each time you open or refresh.") {
                            DashboardViewModel.debugInsightPrompt(context: DashboardContext(
                                readSources: settings.readSources,
                                weeklyStructure: memory.weeklyStructure,
                                makeBackend: settings.makeSummaryBackend,
                                aiInsightEnabled: settings.isVisible(.aiInsight),
                                trendsEnabled: false,
                                streakEnabled: false
                            ))
                        }
                    } label: {
                        Label("Dashboard Insight Prompt", systemImage: "sparkles")
                    }
                    NavigationLink {
                        MemoryDebugView(memory: memory)
                    } label: {
                        Label("Storage (coach_memory.json)", systemImage: "curlybraces")
                    }
                    NavigationLink {
                        ReportsDebugView()
                    } label: {
                        Label("Reports", systemImage: "exclamationmark.bubble")
                    }
                }
                Button {
                    plannedTSSRecomputeCount = TrainingDataStore.shared.recomputePlannedTSS()
                } label: {
                    Label("Recompute planned TSS", systemImage: "arrow.triangle.2.circlepath")
                }
                .alert(
                    "Planned TSS recomputed",
                    isPresented: Binding(
                        get: { plannedTSSRecomputeCount != nil },
                        set: { if !$0 { plannedTSSRecomputeCount = nil } }
                    )
                ) {
                    Button("OK") { plannedTSSRecomputeCount = nil }
                } message: {
                    Text("\(plannedTSSRecomputeCount ?? 0) workout(s) updated against the current thresholds.")
                }
                Button(role: .destructive) {
                    showClearDBConfirm = true
                } label: {
                    Label("Clear local database", systemImage: "externaldrive.badge.xmark")
                }
                .alert("Clear local database?", isPresented: $showClearDBConfirm) {
                    Button("Clear", role: .destructive) {
                        TrainingDataStore.shared.deleteAllData()
                        DataSyncCoordinator.shared.resetSyncState()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Deletes all synced workouts, performance metrics and scheduled workouts from the local database and resets the sync state. Your profile and settings are kept; data re-syncs on next launch.")
                }
                Button(role: .destructive) {
                    showDeletePerfConfirm = true
                } label: {
                    Label("Delete historical performance data", systemImage: "chart.line.downtrend.xyaxis")
                }
                .alert("Delete historical performance data?", isPresented: $showDeletePerfConfirm) {
                    Button("Delete", role: .destructive) {
                        TrainingDataStore.shared.deletePerformanceMetrics()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Removes the stored performance history (FTP, VO₂max, thresholds, zones, weight). Daily wellness (sleep, resting HR, HRV) and your activities are kept; values re-sync from Garmin on the next sync or backfill.")
                }
                Button(role: .destructive) {
                    showDeleteMaxHRConfirm = true
                } label: {
                    Label("Delete max HR history", systemImage: "heart.slash")
                }
                .alert("Delete max HR history?", isPresented: $showDeleteMaxHRConfirm) {
                    Button("Delete", role: .destructive) {
                        TrainingDataStore.shared.deleteMetricSeries("max_hr")
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Removes every stored max-HR reading. Garmin sends max HR as a current setting with no date of its own, so a wrong value stays on the days it was synced and no resync rewrites it — clearing lets the next sync, or your own entry, stand alone. LTHR and threshold pace both depend on it.")
                }
            } header: {
                Text("Developer")
            } footer: {
                Text("Debug mode shows the coach's hidden tool calls as messages in the chat and logs the full prompt to the console.")
            }
            #endif

            Section("About") {
                LabeledContent("TriGenius", value: "AI Triathlon Coach")
                LabeledContent("Version", value: Self.appVersion)
            }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $showsTabBarEditor) { TabBarEditorView(settings: settings) }
        .task {
            calendarAccess = CalendarService.shared.accessState
            garminConnected = await GarminAuth.shared.isAuthenticated
        }
        .onReceive(NotificationCenter.default.publisher(for: .garminAuthDidChange)) { _ in
            Task { garminConnected = await GarminAuth.shared.isAuthenticated }
        }
    }

    private func row<Destination: View>(_ title: String, icon: String, value: String? = nil, warning: Bool = false,
                                        @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            LabeledContent {
                Text(value ?? "").foregroundStyle(warning ? Theme.Palette.warning : Color.secondary)
            } label: {
                Label(title, systemImage: icon)
            }
        }
    }

    // MARK: - Row values

    private var feedbackValue: String {
        let count = ReplyRatingStore.shared.ids.count
        return count == 1 ? "1 rating" : "\(count) ratings"
    }

    private var garminMissing: Bool {
        !garminConnected && (settings.readSources.contains(.garmin) || settings.writeTarget == .garmin)
    }

    private var calendarValue: String {
        switch calendarAccess {
        case .authorized: "On"
        case .notDetermined: "Not set up"
        case .denied: "Access denied"
        }
    }

    private var sportsValue: String {
        let sports = SportFamily.selectable.filter(memory.weeklyStructure.trains)
        return sports == SportFamily.selectable ? "All sports" : sports.map(\.displayName).joined(separator: ", ")
    }

    /// What still keeps the selected backend from answering, if anything.
    private var aiModelIssue: String? {
        switch settings.selectedBackend {
        case .openRouter where settings.openRouterAPIKey.isEmpty: "API key required"
        case .lmStudio where settings.lmStudioBaseURL.isEmpty: "Server URL required"
        default: nil
        }
    }

    private var notificationsValue: String {
        let count = reminders.rules.filter(\.enabled).count
        if count == 0 { return settings.proactiveNotifications ? "Form alerts" : "Off" }
        return count == 1 ? "1 reminder" : "\(count) reminders"
    }

    /// Full user-data erase for the Privacy & Data section (Guideline 5.1.1-v):
    /// every piece of personal data and every consent, so every store that holds some
    /// belongs here — the CloudKit-mirrored ones, the device-local files, the caches
    /// and the widget's snapshot. Revoking cloud-AI consent reverts the coach to
    /// on-device. Settings in UserDefaults are kept.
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
        RouteCache.clear()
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

    /// Marketing version + build, e.g. "0.0.3 (13)".
    static var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }
}
