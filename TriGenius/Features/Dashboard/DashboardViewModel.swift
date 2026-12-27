import Foundation

// MARK: - Dashboard ViewModel
//
// Reads exclusively from the local `TrainingDataStore` (the source-agnostic
// single source of truth) plus the analytics layer — NOT live from HealthKit.

/// The bits of app/athlete state the dashboard needs that don't live in the DB:
/// the active data source, the plan/structure feeding weekly targets, and a
/// factory for the active LLM backend (the AI insight). Lives on the MainActor.
struct DashboardContext {
    let readSources: Set<DataSource>
    let weeklyStructure: WeeklyStructure
    let makeBackend: () -> LLMBackend
    /// Whether the athlete opted into the AI insight card (Settings → Dashboard).
    let aiInsightEnabled: Bool
    let trendsEnabled: Bool
    let thisWeekEnabled: Bool
    /// The Pinned section's cards — the only ones `stats` loads for.
    var pinnedCards: [StatCard] = []
}

/// One day in the forward-looking Agenda: completed activities (today) and
/// planned workouts (today + upcoming).
struct AgendaDay: Identifiable {
    let date: Date
    let completed: [WorkoutRecord]
    let planned: [WorkoutRecord]
    var id: Date { date }
}

@MainActor
@Observable
final class DashboardViewModel {
    /// The Pinned cards' state, at the dashboard's one-month window (the marker tiles
    /// take three months, `DashboardView`). Its PMC, season plan and week targets also
    /// feed the banner, the insight and the widget.
    let stats = StatisticsViewModel(weeklyStructure: WeeklyStructure(), range: .oneMonth)
    var weeklyBuckets: [TrainingVolume.WeekBucket] = []
    var agendaDays: [AgendaDay] = []
    /// Tissue Load, from `TissueLoadModel` over the store (`TissueCardModel.Input.live`).
    var tissueCard: TissueCardModel?
    var tissueInput: TissueCardModel.Input?
    var tissueGrid: TissueGridModel?
    var tissueChronic: TissueChronicModel?
    /// The free days of the coming week, for the offer to plan them.
    var freeDays: WeekLayout?
    private(set) var trends: [Trend] = []
    /// Nil while its card is hidden.
    private(set) var thisWeek: (streak: PlanStreak, message: ThisWeek.Message)?
    /// Set when last night was too short for today's hard session.
    var sleepSignal: ProactiveSignal?
    var tissueHint: TissueHint?
    var insight: String?
    var isLoading = false
    var errorMessage: String?

    private var hasLoaded = false
    /// The store revision the last load read.
    private var loadedRevision: Int?
    private var insightTask: Task<Void, Never>?

    /// The current (most recent) week bucket, for the "this week" summary.
    var currentWeek: TrainingVolume.WeekBucket? { weeklyBuckets.last }

    func loadInitialIfNeeded(context: DashboardContext) async {
        guard !hasLoaded else { return }
        await load(context: context)
    }

    /// Reload after a store change, unless the last load already read it: a write's
    /// notification arrives a runloop tick later, so a load can come in between.
    func storeDidChange(context: DashboardContext) async {
        guard loadedRevision != TrainingDataStore.shared.revision else { return }
        await load(context: context)
    }

    /// Re-sync from all enabled sources, then recompute everything.
    func refresh(context: DashboardContext) async {
        let synced = await DataSyncCoordinator.shared.syncAll(context.readSources)
        // Push local plan changes down to the provider — including re-creating any
        // TriGenius plan the athlete deleted on the provider side (local is source of
        // truth). syncAll just cleared the dead refs; this re-pushes them.
        await DataSyncCoordinator.shared.reconcileWriteTarget(AppSettings.storedWriteTarget())
        await load(context: context)   // resets errorMessage — set it after, not before.
        if !synced { errorMessage = "Sync failed — showing last synced data." }
    }

    func load(context: DashboardContext) async {
        let perf = Perf.begin("DashboardVM.load"); defer { Perf.end(perf) }
        isLoading = true
        errorMessage = nil

        let store = TrainingDataStore.shared
        loadedRevision = store.revision
        // The weekly buckets' window, which today's agenda lies in; newest first.
        let records = store.activities(since: TrainingVolume.recentWeekStarts().first)
        stats.weeklyStructure = context.weeklyStructure
        stats.cards = context.pinnedCards
        stats.load()
        weeklyBuckets = TrainingVolume.weeklyBuckets(records: records)
        let atpPlan = stats.plan
        if let week = stats.week { WeeklyTargetSnapshotWriter.write(week) }

        agendaDays = Self.buildAgenda(records: records, store: store)

        let tissue = TissueCardModel.Input.live(atpPlan: atpPlan)
        tissueInput = tissue?.input
        tissueCard = (tissue?.input).flatMap { TissueCardModel.make($0) }
        tissueGrid = (tissue?.input).flatMap { TissueGridModel.make($0) }
        tissueChronic = tissue?.chronic.flatMap { TissueChronicModel.make(history: $0) }

        freeDays = WeekPlanner.layout(weeklyStructure: context.weeklyStructure, atpPlan: atpPlan,
                                      tissue: tissue?.input, form: stats.pmc?.snapshot?.tsb)
        sleepSignal = ProactiveCoach.sleepSignal()
        tissueHint = ProactiveCoach.tissueHint(tissue?.input, shortNight: sleepSignal != nil)
        loadTrends(context: context)
        loadThisWeek(context: context)

        hasLoaded = true
        isLoading = false

        refreshInsight(context: context)
        MarkerMilestoneStore.shared.check()
        await stats.loadMetrics()
    }

    func loadTrends(context: DashboardContext) {
        trends = context.trendsEnabled ? Trend.current(isSynced: DataSyncCoordinator.shared.isLastWeekSynced(context.readSources)) : []
    }

    func loadThisWeek(context: DashboardContext) {
        guard context.thisWeekEnabled else {
            thisWeek = nil
            return
        }
        let store = TrainingDataStore.shared
        let streak = store.planStreak(atpPlan: stats.plan, isSynced: DataSyncCoordinator.shared.isLastWeekSynced(context.readSources))
        let slots = (freeDays?.slots ?? []).filter { TrainingVolume.weekStart(of: $0.date) == streak.current?.start }.map(\.family)
        thisWeek = (streak, ThisWeek.message(week: streak.current, isInReach: streak.isInReach, open: store.openSessions(),
                                             unplanned: stats.week.map { ThisWeek.unplanned($0, slots: slots) } ?? []))
    }

    /// A newly pinned card needs its data; nothing else on the dashboard moved.
    func loadPinned(context: DashboardContext) async {
        stats.cards = context.pinnedCards
        stats.load()
        await stats.loadMetrics()
    }

    // MARK: - Agenda

    /// How many days ahead the Agenda surfaces planned workouts.
    private static let agendaUpcomingDays = 7

    private static func buildAgenda(records: [WorkoutRecord], store: TrainingDataStore) -> [AgendaDay] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let end = cal.date(byAdding: .day, value: agendaUpcomingDays, to: today) ?? today
        // `openScheduledWorkouts` already drops plans whose completion has landed,
        // so a done session never shows twice (pending plan + completed ✓).
        let planned = store.openScheduledWorkouts(from: today, to: end)

        var days: [AgendaDay] = []
        for offset in 0...agendaUpcomingDays {
            guard let day = cal.date(byAdding: .day, value: offset, to: today) else { continue }
            // Completed activities only matter for today (past days roll off the agenda).
            let completed = offset == 0
                ? records.filter { cal.isDate($0.date, inSameDayAs: day) }.sorted { $0.date < $1.date }
                : []
            let dayPlanned = planned.filter { cal.isDate($0.date, inSameDayAs: day) }
            if completed.isEmpty && dayPlanned.isEmpty { continue }
            days.append(AgendaDay(date: day, completed: completed, planned: dayPlanned))
        }
        return days
    }

    // MARK: - AI insight

    private func refreshInsight(context: DashboardContext) {
        guard context.aiInsightEnabled else {
            insightTask?.cancel()
            insight = nil
            return
        }
        let targets = stats.week?.targets ?? [:]
        let fallback = Self.heuristicInsight(week: stats.week, currentWeek: currentWeek)
        let (summary, signature) = DashboardInsightInput.build(
            store: TrainingDataStore.shared,
            pmc: stats.pmc,
            weeklyBuckets: weeklyBuckets,
            targets: targets,
            projections: stats.week?.projections ?? [:],
            weeklyStructure: context.weeklyStructure,
            atpPlan: stats.plan
        )

        if let cached = DashboardInsight.cached(signature: signature) {
            insight = cached
            return
        }
        // Show the heuristic immediately, then upgrade to the AI line when ready.
        insight = fallback
        insightTask?.cancel()
        insightTask = Task { [weak self] in
            let text = await DashboardInsight.generate(
                summary: summary,
                signature: signature,
                fallback: fallback,
                makeBackend: context.makeBackend
            )
            guard !Task.isCancelled else { return }
            self?.insight = text
        }
    }

    /// Discipline furthest below its weekly target (by time) and its shortfall in
    /// minutes — the shared basis for the heuristic insight line and the tap-through
    /// follow-up prompt. nil when no discipline is meaningfully behind.
    private static func worstGap(week: WeekTargets?, currentWeek: TrainingVolume.WeekBucket?) -> (family: SportFamily, gapMinutes: Double)? {
        let gaps: [(SportFamily, Double)] = (week?.visibleFamilies ?? []).map { fam in
            let actual = currentWeek?.totals(for: fam).durationMinutes ?? 0
            let target = week?.target(for: fam).durationMinutes ?? 0
            return (fam, target - actual)
        }
        guard let worst = gaps.max(by: { $0.1 < $1.1 }), worst.1 > 15 else { return nil }
        return (worst.0, worst.1)
    }

    private static func heuristicInsight(week: WeekTargets?, currentWeek: TrainingVolume.WeekBucket?) -> String {
        guard let worst = worstGap(week: week, currentWeek: currentWeek) else {
            return "Nicely balanced week so far — keep it up."
        }
        return "You're still short ~\(durationHM(worst.gapMinutes)) of \(worst.family.displayName.lowercased()) to hit this week's target."
    }

    /// Deterministic chat prompt to pre-fill (unsent) when the athlete taps the AI
    /// insight card — mirrors the same worst-gap read the card itself is built on.
    var insightFollowUpPrompt: String {
        if let worst = Self.worstGap(week: stats.week, currentWeek: currentWeek) {
            return "Plan a \(worst.family.displayName.lowercased()) workout for me this week."
        }
        return "Give me a quick review of my training week."
    }

    /// The complete prompt sent to generate the dashboard one-liner — the static
    /// system prompt plus the live, pre-classified data summary that goes out as
    /// the user message — assembled from the current local store + plan. Pure and
    /// side-effect-free (no widget write, no backend call / caching), so the Debug
    /// Mode viewer in Settings can show exactly what the model would receive.
    static func debugInsightPrompt(context: DashboardContext) -> String {
        let store = TrainingDataStore.shared
        let pmc = PMCEngine.current()
        let weeklyBuckets = TrainingVolume.weeklyBuckets(records: store.activities(since: TrainingVolume.recentWeekStarts().first))
        let atpPlan = ATPEngine.current(pmc: pmc)
        let week = WeeklyTargets.thisWeek(weeklyStructure: context.weeklyStructure, atpPlan: atpPlan,
                                          creditFactor: AppSettings.storedCreditFactor(), store: store)

        let (summary, _) = DashboardInsightInput.build(
            store: store,
            pmc: pmc,
            weeklyBuckets: weeklyBuckets,
            targets: week.targets,
            projections: week.projections,
            weeklyStructure: context.weeklyStructure,
            atpPlan: atpPlan
        )
        return """
        ===== SYSTEM PROMPT =====

        \(DashboardInsight.systemPrompt)

        ===== USER MESSAGE (live data) =====

        \(summary)
        """
    }
}
