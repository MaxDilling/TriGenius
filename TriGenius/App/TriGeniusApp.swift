import SwiftUI
import SwiftData
import TipKit

// MARK: - App Root

@main
struct TriGeniusApp: App {
    @StateObject private var memory = CoachMemory()
    @StateObject private var settings = AppSettings()
    @State private var router = CoachRouter()
    @State private var brain: CoachBrain?
    @AppStorage(SetupView.doneKey) private var isSetUp = false
    /// True once the app has been fully backgrounded, so we can tell a real return
    /// from a launch/`.inactive` blip and only then check for stale data.
    @State private var wasBackgrounded = false
    @State private var isForegroundSyncing = false
    @Environment(\.scenePhase) private var scenePhase

    /// Re-sync on return to the foreground once the on-screen data has aged past this
    /// window — covers an app left open for hours (esp. iOS, where the process lingers
    /// in RAM and would otherwise keep showing the previous sync's data).
    private static let staleForegroundSyncInterval: TimeInterval = 6 * 3600

    init() {
        Perf.event("appInit")
        // Register the background-refresh handler before launch completes, as
        // BGTaskScheduler requires. No-op on macOS.
        BackgroundCoordinator.shared.register()
        KeychainStore.migrateAccessibility()
        try? Tips.configure()
    }

    var body: some Scene {
        WindowGroup {
            if !isSetUp {
                SetupView(settings: settings, memory: memory, onFinish: finishSetup)
            } else if let brain {
                RootTabView(brain: brain, memory: memory, settings: settings, router: router) {
                    applyBackend(to: brain)
                }
                .environmentObject(settings)
                .environmentObject(memory)
            } else {
                ProgressView()
                    .task { await setupBrain() }
            }
        }
        .modelContainer(TrainingDataStore.shared.container)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                wasBackgrounded = true
                // Queue a background refresh when leaving the foreground, so proactive
                // signals can be evaluated while the app is suspended.
                if settings.proactiveNotifications {
                    BackgroundCoordinator.shared.schedule()
                }
            case .active where wasBackgrounded:
                wasBackgrounded = false
                // The estimated thresholds resolve against `.now` — the observation
                // window and the staleness a confidence reports both move with the
                // date, so a day spent in the background changes them
                // with no row having been written. `refreshIfStale()` alone does not
                // cover it: below the staleness interval it syncs nothing and posts
                // nothing, which is why reopening the app showed the old numbers.
                TrainingDataStore.shared.invalidateResolvedValues()
                refreshIfStale()
            default:
                break
            }
        }
        .commands {
            #if os(macOS)
            CheckForUpdatesCommand()
            #endif
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { router.selectedTab = .area(.settings) }
                    .keyboardShortcut(",")
            }
        }
    }

    private func finishSetup() {
        WhatsNew.markSeen()
        isSetUp = true
        // Only a setup after "Delete all my data" finds a coach; the first one is made next.
        guard let brain else { return }
        applyBackend(to: brain)
        router.selectedTab = .area(.dashboard)
        sync()
    }

    private func setupBrain() async {
        // The unit-test bundle is injected into this app as its host; skip the
        // launch sync pipeline (network/HealthKit) so tests stay fast and offline.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        // Allow notifications to present while the app is in the foreground —
        // without this, reminders fired from the Test Reminders screen are
        // silently suppressed by iOS.
        NotificationCenterService.shared.configure()
        // Mirror the iCloud-KVS ignored-workout blacklist into the local store and
        // keep watching for changes from the athlete's other devices.
        IgnoredWorkouts.startSync()
        // Same mirror for the threshold-calculation opt-ins: they describe the athlete,
        // so both devices reading one store must resolve the same numbers.
        AthleteSettingsSync.startSync(into: settings)
        // Translate pre-layer workout rows (planned slot, actual date/time,
        // override layer) before anything reads or syncs the store.
        TrainingDataStore.shared.migrateWorkoutLayersIfNeeded()
        // Route a tapped notification's follow-up prompt into the chat (unsent).
        NotificationCenterService.shared.onNotificationTap = { [router] prompt in
            router.openChat(prefill: prompt)
        }
        NotificationCenterService.shared.onWorkoutTap = { [router] id in
            router.openWorkout(id: id)
        }
        let b = CoachBrain(memory: memory, readSources: settings.readSources, writeTarget: settings.writeTarget)
        // Live read of Debug Mode — captured once so toggling never resets the chat.
        b.isDebugEnabled = { [weak settings] in settings?.debugMode ?? false }
        applyBackend(to: b)
        router.news = WhatsNew.atLaunch()
        // Reveal the UI immediately from the cached SwiftData store — the migrations
        // above are local and instant; the network sync must NOT gate first paint.
        brain = b
        sync()
    }

    /// The launch sync.
    private func sync() {
        // In the background: its store writes post `trainingDataDidChange`, so the
        // Dashboard/Calendar/etc. refresh in place when fresh data lands. (Trade-off:
        // for the first ~seconds the coach reads last-sync data — acceptable, the store
        // already holds the previous run's history and this self-heals on arrival.)
        let readSources = settings.readSources
        let writeTarget = settings.writeTarget
        Task {
            await DataSyncCoordinator.shared.syncAll(readSources)
            askForWorkoutFeedback()
            // Push any upcoming plans the active write target hasn't seen yet (e.g. after
            // a target switch), so nothing is lost.
            await DataSyncCoordinator.shared.reconcileWriteTarget(writeTarget)
            // Re-register OS-scheduled reminders — pending requests are cleared on
            // reboot / app update, so reconcile on every launch.
            await ReminderScheduler.shared.reconcile()
            await WeekPlanner.shared.fillFreeDays(settings: settings)
        }
    }

    /// On return to the foreground, refresh silently if any enabled read source's data
    /// is older than `staleForegroundSyncInterval` (or was never synced). Mirrors the
    /// launch sync's data path (sans reminder reconcile). No-op while the brain is still
    /// initialising (the launch sync covers that), during the setup or a refresh is already in flight.
    private func refreshIfStale() {
        guard isSetUp, brain != nil, !isForegroundSyncing else { return }
        let sources = settings.readSources
        let coordinator = DataSyncCoordinator.shared
        let stale = sources.contains { source in
            guard let last = coordinator.lastSync(for: source) else { return true }
            return Date().timeIntervalSince(last) > Self.staleForegroundSyncInterval
        }
        guard stale else {
            // An app left open overnight begins its day here.
            Task { await WeekPlanner.shared.fillFreeDays(settings: settings) }
            return
        }
        isForegroundSyncing = true
        let writeTarget = settings.writeTarget
        Task {
            await coordinator.syncAll(sources)
            askForWorkoutFeedback()
            await coordinator.reconcileWriteTarget(writeTarget)
            isForegroundSyncing = false
            await WeekPlanner.shared.fillFreeDays(settings: settings)
        }
    }

    /// The post-workout question as a sheet, once a foreground sync has brought in
    /// an unrated session.
    private func askForWorkoutFeedback() {
        guard let workout = BackgroundCoordinator.shared.workoutAwaitingFeedback() else { return }
        BackgroundCoordinator.shared.markFeedbackAsked(workout)
        router.feedbackWorkoutID = workout.id
    }

    private func applyBackend(to brain: CoachBrain) {
        // Web search only on the OpenRouter backend — the on-device backend must
        // not leak chat-derived queries to a cloud provider.
        brain.setWebSearch(enabled: settings.selectedBackend == .openRouter && settings.openRouterWebSearch)
        brain.setSources(read: settings.readSources, write: settings.writeTarget)
        brain.setBackends(chat: settings.makeBackend(), plan: settings.makePlanBackend())
        // Re-push upcoming plans to the (possibly newly chosen) write target.
        Task { await DataSyncCoordinator.shared.reconcileWriteTarget(settings.writeTarget, extendingSeries: false) }
    }
}
