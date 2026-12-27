import Foundation
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

// MARK: - Background Coordinator
//
// Schedules a periodic background refresh that re-syncs the latest training
// data, recomputes the PMC, and — when the athlete opted into proactive
// notifications — surfaces the highest-severity ProactiveCoach signal as a local
// notification. This is the "second sink" the ProactiveCoach was split for: the
// SAME trigger evaluation feeds both the system-prompt section (in-chat) and
// these notifications (background).
//
// BGTaskScheduler is iOS-only; on macOS the methods are no-ops so call sites stay
// platform-agnostic.

@MainActor
final class BackgroundCoordinator {
    static let shared = BackgroundCoordinator()
    private init() {}

    /// Must match the `BGTaskSchedulerPermittedIdentifiers` Info.plist entry.
    static let refreshTaskID = "com.trigenius.refresh"

    /// Minimum spacing between background refreshes (~6h). The system decides the
    /// actual cadence based on usage; this is a floor, not a guarantee.
    private let minInterval: TimeInterval = 6 * 60 * 60

    // MARK: - Registration / scheduling

    /// Register the background task handler. Call once, early in app launch
    /// (before `application(_:didFinishLaunchingWithOptions:)` returns).
    func register() {
        #if os(iOS)
        // `.main`, never `nil`: the launch handler is `@MainActor` (this type is),
        // and BGTaskScheduler would otherwise call it on its own serial queue —
        // the isolation check traps before `handle` ever runs.
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.refreshTaskID,
            using: .main
        ) { [weak self] task in
            guard let task = task as? BGAppRefreshTask else { return }
            self?.handle(task)
        }
        #endif
    }

    /// Request a future background refresh. Safe to call repeatedly. No-op when
    /// the identifier isn't permitted (misconfigured plist) — it just won't run.
    func schedule() {
        #if os(iOS)
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: minInterval)
        Task {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                // Typically BGTaskSchedulerErrorDomain — not permitted, simulator, or
                // already-pending. Non-fatal; the feature simply stays dormant.
                print("⏱️ [TriGenius] background refresh not scheduled: \(error.localizedDescription)")
            }
        }
        #endif
    }

    /// Stop future background refreshes (athlete turned notifications off).
    func cancel() {
        #if os(iOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshTaskID)
        #endif
    }

    // MARK: - Task handling

    #if os(iOS)
    private func handle(_ task: BGAppRefreshTask) {
        // Always chain the next refresh so the cadence keeps going.
        schedule()

        let work = Task { @MainActor in
            await self.runProactiveCheck()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            work.cancel()
            task.setTaskCompleted(success: false)
        }
    }
    #endif

    // MARK: - Shared proactive check

    /// Sync the active source, recompute the PMC, and post a proactive
    /// notification if warranted. Reused by the background task and (optionally)
    /// a foreground refresh. Gated on the athlete's notification opt-in.
    func runProactiveCheck() async {
        guard UserDefaults.standard.bool(forKey: AppSettings.proactiveNotificationsKey) else { return }

        await DataSyncCoordinator.shared.syncAll(AppSettings.storedReadSources())
        // Re-push local plan changes to the provider (incl. re-creating plans the
        // athlete deleted on the provider side — local is the source of truth).
        await DataSyncCoordinator.shared.reconcileWriteTarget(AppSettings.storedWriteTarget())

        // The snapshot doesn't need the forward projection (only the weekly-target
        // check below uses planned workouts), so skip it here.
        let pmc = PMCEngine.current(forecastDays: 0)
        var signals = ProactiveCoach.signals(from: pmc.snapshot)

        // Weekly-target-at-risk warning: compare
        // this week's per-discipline target against the projected close (completed
        // + still-planned). The targets need the athlete's plan/structure; a fresh
        // CoachMemory reads the persisted coach_memory.json on init.
        let weeklyStructure = CoachMemory().weeklyStructure
        let week = WeeklyTargets.thisWeek(weeklyStructure: weeklyStructure,
                                          atpPlan: ATPEngine.current(pmc: pmc),
                                          creditFactor: AppSettings.storedCreditFactor())
        signals += ProactiveCoach.weeklyTargetSignals(targets: week.targets, projection: week.projections,
                                                      sports: weeklyStructure.countedSports)

        let sleep = ProactiveCoach.sleepSignal()
        if let sleep { signals.append(sleep) }
        if let tissue = ProactiveCoach.tissueHint(TissueCardModel.Input.live(atpPlan: nil)?.input, shortNight: sleep != nil) {
            signals.append(ProactiveSignal(tissue))
        }

        // Refresh the Home Screen widget's snapshot from the same numbers, so it
        // stays current even when the app is only woken in the background.
        WeeklyTargetSnapshotWriter.write(week)

        await NotificationCenterService.shared.postDailyDigest(signals)

        await deliverDueDynamicReminders()

        await askForWorkoutFeedback()
    }

    // MARK: - Workout feedback

    private static let feedbackAskedKey = "trigenius.notify.feedbackAskedWorkout"

    /// The latest session of today or yesterday, when it carries neither feel nor
    /// RPE (a rating given on the watch arrives with the activity) and hasn't been
    /// asked about yet. `markFeedbackAsked` is what makes the question a one-off
    /// across the notification and the in-app sheet.
    func workoutAwaitingFeedback(now: Date = Date()) -> WorkoutRecord? {
        let cal = Calendar.current
        guard let since = cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: now)),
              let latest = TrainingDataStore.shared.activities(since: since)
                .max(by: { ($0.date, $0.startMinute ?? 0) < ($1.date, $1.startMinute ?? 0) }),
              latest.id != UserDefaults.standard.string(forKey: Self.feedbackAskedKey),
              let details = latest.detailsJSON.jsonObject,
              details["feel"] == nil, details["rpe"] == nil
        else { return nil }
        return latest
    }

    func markFeedbackAsked(_ workout: WorkoutRecord) {
        UserDefaults.standard.set(workout.id, forKey: Self.feedbackAskedKey)
    }

    private func askForWorkoutFeedback() async {
        guard !ReminderStore.shared.isWithinQuietHours(), let workout = workoutAwaitingFeedback() else { return }
        let posted = await NotificationCenterService.shared.post(
            title: "How was \(workout.name)?",
            body: "Rate the effort and how it felt.",
            identifier: "trigenius.feedback.\(workout.id)",
            workoutID: workout.id)
        if posted { markFeedbackAsked(workout) }
    }

    // MARK: - Dynamic reminders
    //
    // "Erweiterte Reminder": dynamic reminders compose their body from fresh data,
    // so they can't be a fixed OS calendar trigger — they're delivered from this
    // refresh when due (configured time passed today, not in quiet hours, not
    // already sent today). Static reminders fire directly via the OS (see
    // ReminderScheduler) and don't need the background path.

    /// Post any dynamic reminders that have come due. The store already filters by
    /// time-of-day, weekday and quiet hours; the scheduler guards per-day dedup.
    private func deliverDueDynamicReminders() async {
        for rule in ReminderStore.shared.dueDynamicRules()
        where !ReminderScheduler.shared.dynamicDeliveredToday(rule.id) {
            guard let body = await composeDynamicBody(for: rule.kind) else { continue }
            let posted = await NotificationCenterService.shared.post(
                title: "TriGenius",
                body: body,
                identifier: "trigenius.reminder.dyn.\(rule.id)",
                followUpPrompt: rule.kind.followUpPrompt
            )
            if posted { ReminderScheduler.shared.markDynamicDelivered(rule.id) }
        }
    }

    /// Developer/testing: compose and immediately deliver a dynamic reminder,
    /// bypassing the per-day dedup. Returns the delivered body, or nil when there
    /// was nothing worth saying for that kind right now.
    @discardableResult
    func sendDynamicReminderTest(_ kind: ReminderKind) async -> String? {
        guard let body = await composeDynamicBody(for: kind) else { return nil }
        await NotificationCenterService.shared.post(
            title: "TriGenius",
            body: body,
            identifier: "trigenius.reminder.test.\(UUID().uuidString)",
            followUpPrompt: kind.followUpPrompt
        )
        return body
    }

    /// Build the notification body for a dynamic reminder from current data.
    /// Returns nil to skip delivery (nothing worth saying).
    func composeDynamicBody(for kind: ReminderKind) async -> String? {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: Date())
        let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let store = TrainingDataStore.shared
        let todays = store.asExpected(store.scheduledWorkouts(from: dayStart, to: dayEnd))

        switch kind {
        case .todaysWorkout:
            guard !todays.isEmpty else { return "No workout planned today — enjoy the rest day." }
            let parts = todays.map { w -> String in
                let family = SportFamily(sportKey: w.sport).displayName
                let mins = w.plannedDurationMinutes
                var s = family
                if mins > 0 { s += " · \(durationHM(mins))" }
                if let start = w.startMinute { s += " @ \(MinuteOfDay.format(start))" }
                return s
            }
            return "Today's training: " + parts.joined(separator: ", ")

        case .sleepAdvice:
            let planned = PMCEngine.plannedLoadByDay(todays).values.first ?? .init()
            let load = planned.label(planned: true).map { " (\($0))" } ?? ""
            let sleep = await recentSleepHours()
            let demanding = planned.total >= 80
            if let sleep, sleep < 6.5 {
                return demanding
                    ? "You slept ~\(String(format: "%.1f", sleep))h and have a demanding day planned\(load). Consider easing the intensity or shifting the hard session."
                    : "You slept ~\(String(format: "%.1f", sleep))h — keep today easy and prioritise recovery."
            }
            if demanding {
                return "Demanding session planned today\(load). Make sure you're well recovered before going hard."
            }
            return nil

        default:
            return nil
        }
    }

    /// Best-effort most-recent night's sleep duration from the local wellness
    /// time series (populated by the data-source sync). Returns the latest stored
    /// night within the last two days, or nil for load-only advice when none.
    private func recentSleepHours() async -> Double? {
        let cutoff = Calendar.current.date(byAdding: .day, value: -2, to: Calendar.current.startOfDay(for: Date()))!
        let recent = await TrainingDataStore.shared.metricHistory("sleep_duration_h").filter { $0.date >= cutoff }
        guard let last = recent.last, last.value > 0 else { return nil }
        return last.value
    }
}
