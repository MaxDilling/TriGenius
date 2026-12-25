import SwiftUI
import Combine

// MARK: - Dashboard View
//
// The athlete's home screen. A `ScreenHeader` greeting the athlete by name, with
// Settings as its one control and the plan line (current ATP period + countdown to
// the next A event → Plan page) under it, a `MarkerMilestoneCard` when a performance
// marker has improved, then the `DashboardSection` blocks in the athlete's configured
// order/visibility (`AppSettings.dashboardLayout`):
//   • Up Next: the next four workouts — today's completed, then upcoming
//     planned — one row per workout → its detail screen.
//   • Pinned: the athlete's pick of `StatCard`s (`AppSettings.pinnedCards`), each
//     opening its own detail; the heading's "All Stats" → StatisticsView.
//   • Tissue Load: the structural load card → its grid / group detail.
//   • AI insight: the coach's one-line read on the week → chat, prefilled.
//
// "Edit Dashboard" beneath them opens `DashboardLayoutView` as a sheet.
//
// Everything that leads somewhere carries a `Chevron`.
//
// Everything reads from the local DB via DashboardViewModel (source-agnostic).

struct DashboardView: View {
    let readSources: Set<DataSource>
    var athleteName: String?
    let weeklyStructure: WeeklyStructure
    @ObservedObject var memory: CoachMemory
    let makeBackend: () -> LLMBackend
    // Settings is reached from the dashboard header, so the screen needs what
    // `SettingsView` requires.
    let brain: CoachBrain
    @ObservedObject var settings: AppSettings
    let onBackendChanged: () -> Void

    @Environment(CoachRouter.self) private var router
    @State private var viewModel = DashboardViewModel()
    @State private var tissueMode: TissueCardMode = .sevenDays
    @State private var showsTissueGrid = false
    /// The group a tapped Tissue Load row opens.
    @State private var selectedGroup: TissueGroup?
    @State private var showsLayout = false
    /// The improvement whose marker page is open.
    @State private var openedMilestone: MarkerMilestone?
    @State private var isOnScreen = false
    @Environment(\.scenePhase) private var scenePhase
    private let milestones = MarkerMilestoneStore.shared

    private var wide = WideLayout()

    private var context: DashboardContext {
        DashboardContext(
            readSources: readSources,
            weeklyStructure: weeklyStructure,
            makeBackend: makeBackend,
            aiInsightEnabled: settings.isVisible(.aiInsight),
            pinnedCards: settings.pinnedCards
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.xl) {
                if viewModel.isLoading && viewModel.stats.pmc == nil {
                    ProgressView("Loading…").padding(.top, 60)
                } else {
                    if let error = viewModel.errorMessage {
                        Text(error).font(.caption).foregroundStyle(Theme.Palette.danger)
                    }
                    header
                    milestoneCard
                    ForEach(settings.dashboardLayout.filter(\.isVisible)) { item in
                        sectionView(item.section)
                    }
                    Button("Edit Dashboard") { showsLayout = true }
                        .buttonStyle(.glass)
                }
            }
            .padding(Theme.Spacing.l)
            .animation(.snappy, value: milestones.milestones)
        }
        .background(Color.appBackground)
        .onAppear { isOnScreen = true }
        .onDisappear { isOnScreen = false }
        .navigationDestination(item: $openedMilestone) { milestone in
            if let metric = PerformanceMetric.metric(for: milestone.key) {
                MetricDetailDestination(metric: metric, date: milestone.since)
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        // Unstructured Task so the sync survives the reloads it triggers along the way
        // (`trainingDataDidChange` fires mid-sync from the metrics ingest, re-rendering
        // this view) — `.refreshable`'s own task gets cancelled by that re-render before
        // the Garmin fetch for new workouts even starts, which is why a manual pull
        // silently missed new activities that only showed up after an app restart.
        .refreshable { await Task { await viewModel.refresh(context: context) }.value }
        .task { await viewModel.loadInitialIfNeeded(context: context) }
        // Any local-store mutation (coach `add_workout`, a sync, a Calendar
        // reschedule/delete) updates the DB but not this view's cached snapshot;
        // reload (no network) when it changes.
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in
            Task { await viewModel.storeDidChange(context: context) }
        }
        // The ATP lives in SwiftData and posts `trainingDataDidChange` on every
        // change, so the notification above already reloads when the plan moves.
        // `weeklyStructure` (the sport-split ratio) lives in `coach_memory.json`, so
        // a coach edit there bypasses that notification — reload on its signature.
        // `.onChange` fires after the new value is in place, so `context` already
        // carries the fresh structure.
        .onChange(of: structureSignature) {
            Task { await viewModel.load(context: context) }
        }
        // Toggling the AI summary on/off (Settings → Dashboard layout) — generate or
        // clear the insight without a full sync. Watches only this section's
        // visibility, not the whole layout, so a mere reorder never re-loads.
        .onChange(of: settings.isVisible(.aiInsight)) {
            Task { await viewModel.load(context: context) }
        }
        .onChange(of: settings.pinnedCards) { old, new in
            if !Set(new).isSubset(of: old) { Task { await viewModel.loadPinned(context: context) } }
        }
        .sheet(isPresented: $showsLayout) {
            NavigationStack {
                DashboardLayoutView(settings: settings)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showsLayout = false } }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 640)
            #endif
        }
    }

    /// Renders one configurable dashboard section (order + visibility come from
    /// `AppSettings.dashboardLayout`; the header stays fixed above them).
    @ViewBuilder private func sectionView(_ section: DashboardSection) -> some View {
        switch section {
        case .upNext: upNext
        case .pinned: pinned
        case .tissueLoad: tissueLoad
        case .aiInsight: aiInsightCard
        }
    }

    /// Cheap, DB-free fingerprint of the non-DB inputs the weekly targets depend on
    /// (the sport-split ratio/floors), so a coach-driven structure edit triggers a
    /// dashboard reload.
    ///
    /// Built from a key-sorted JSON encoding, NOT `"\(dict)"`: a `[String: Any]`
    /// has no stable iteration order (it depends on the per-process random hash
    /// seed), so interpolating it produces a string that "flaps" between renders
    /// even when unchanged — which made `.onChange` fire every render and spun a
    /// 100×/s reload loop. `.sortedKeys` makes the fingerprint depend only on content.
    private var structureSignature: String {
        Self.stableJSON(weeklyStructure.toDict())
    }

    private static func stableJSON(_ dict: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            ScreenHeader(greeting) {
                NavigationLink {
                    SettingsView(
                        brain: brain,
                        settings: settings,
                        memory: memory,
                        onBackendChanged: onBackendChanged
                    )
                } label: {
                    Image(systemName: "gearshape").font(.title3).headerSegment()
                }
                .buttonStyle(.plain)
                .headerPill()
            }
            if let plan = viewModel.stats.plan, !plan.weeks.isEmpty {
                NavigationLink { ATPView() } label: { TrainingPlanBanner(plan: plan) }
                    .buttonStyle(.plain)
            }
        }
    }

    private var greeting: String {
        if let name = athleteName, !name.isEmpty { return "Hi \(name)" }
        return "Hi there"
    }

    // MARK: Milestones

    @ViewBuilder private var milestoneCard: some View {
        if !milestones.milestones.isEmpty {
            MarkerMilestoneCard(
                milestones: milestones.milestones,
                hasPlayed: milestones.hasPlayed,
                isOnScreen: isOnScreen && scenePhase == .active && router.selectedTab == .dashboard
                    && router.feedbackWorkoutID == nil && !showsLayout
                    && !LiveStrengthController.shared.isPresented,
                onPlayed: { milestones.markPlayed() },
                onOpen: { milestone in
                    openedMilestone = milestone
                    milestones.remove(milestone)
                }
            )
            .transition(.opacity.combined(with: .scale(0.96)))
        }
    }

    // MARK: Pinned

    private var pinned: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading("Pinned") {
                NavigationLink { StatisticsView(weeklyStructure: weeklyStructure) } label: {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text("All Stats").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                        Chevron()
                    }
                }
                .buttonStyle(.plain)
            }
            let stats = viewModel.stats
            if stats.pmc?.snapshot == nil {
                Text("No training-load data yet. Sync your activities to see CTL / ATL / TSB.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .contentCard()
            }
            let cards = settings.pinnedCards.filter { $0.metric.map { stats.histories[$0.key] != nil } ?? true }
            ForEach(StatCard.rows(cards, wide: wide.isWide, fitnessParts: stats.pmc?.snapshot?.showsStrength == true), id: \.self) { row in
                if row[0].span(wide: wide.isWide) == nil || (!wide.isWide && row.count == 1) {
                    StatCardView(card: row[0], stats: stats, markerRange: .threeMonths)
                } else if wide.isWide {
                    SpanGrid(columns: 4, spacing: Theme.Spacing.m) {
                        ForEach(row) { card in
                            StatCardView(card: card, stats: stats, markerRange: .threeMonths)
                                .layoutValue(key: SpanGrid.Span.self, value: card.span(wide: true) ?? 1)
                        }
                    }
                } else {
                    LazyVGrid(columns: SummaryTile.columns(wide: false), spacing: Theme.Spacing.m) {
                        ForEach(row) { StatCardView(card: $0, stats: stats, markerRange: .threeMonths) }
                    }
                }
            }
        }
    }

    // MARK: Tissue Load

    // A row opens its group — a conflict row's detail explains the spike and links
    // the session; the rest of the card opens the Tissue Load screen.
    @ViewBuilder private var tissueLoad: some View {
        if let model = viewModel.tissueCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                SectionHeading("Tissue Load")
                // Wide layouts have the room for the whole grid, so they skip the
                // card's edit down to three rows.
                TissueLoadCard(mode: $tissueMode, model: model, chronic: viewModel.tissueChronic,
                               grid: wide.isWide ? viewModel.tissueGrid : nil,
                               onSelect: { selectedGroup = $0 },
                               onAskCoach: { router.openChat(prefill: $0) })
                    .contentShape(Rectangle())
                    .onTapGesture { showsTissueGrid = true }
            }
            .navigationDestination(isPresented: $showsTissueGrid) {
                if let input = viewModel.tissueInput {
                    TissueLoadScreen(input: input, onAskCoach: { router.openChat(prefill: $0) })
                }
            }
            .navigationDestination(item: $selectedGroup) { group in
                if let input = viewModel.tissueInput, let detail = TissueGroupDetailModel.make(group: group, input: input) {
                    TissueGroupDetail(model: detail, onAskCoach: { router.openChat(prefill: $0) })
                }
            }
        }
    }

    // MARK: AI insight

    // The coach's read on the week: a
    // plain sentence marked only by the coach hairline. A heuristic line is surfaced
    // instantly while the model line is generated. Tapping the card carries its read
    // into the chat as a pre-filled (unsent) prompt.
    @ViewBuilder private var aiInsightCard: some View {
        if let insight = viewModel.insight, !insight.isEmpty {
            let parsed = DashboardInsight.parse(insight)
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                CardHeader(title: "Coach", color: .accentColor)
                Text(parsed.text).font(.body.weight(.medium))
                // Its own button consumes the tap, so it routes the coach's specific
                // message rather than the card's generic follow-up.
                if let action = parsed.action {
                    Button(action.label) { router.openChat(prefill: action.message) }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.glass)
                }
            }
            .contentCard()
            .coachAccent()
            .contentShape(Rectangle())
            .onTapGesture { router.openChat(prefill: viewModel.insightFollowUpPrompt) }
        }
    }

    // MARK: Up Next

    /// The next four workouts — today's completed, then upcoming planned — flattened
    /// into a single list so they share one tile with hairline dividers between rows.
    private var upNextItems: [UpNextItem] {
        var items: [UpNextItem] = []
        for day in viewModel.agendaDays {
            for record in day.completed {
                items.append(UpNextItem(date: day.date, record: record))
            }
            for planned in day.planned {
                items.append(UpNextItem(date: day.date, planned: planned))
            }
        }
        return Array(items.prefix(4))
    }

    private var upNext: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading("Up Next")

            let items = upNextItems
            if items.isEmpty {
                Text("No workouts logged or planned.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .contentCard()
            } else if wide.isWide, items.count > 3 {
                // Split in halves rather than interleaved: the agenda is date-sorted,
                // so each column stays chronological on its own.
                let split = (items.count + 1) / 2
                HStack(alignment: .top, spacing: 0) {
                    upNextColumn(Array(items.prefix(split)))
                    Divider()
                    upNextColumn(Array(items.dropFirst(split)))
                }
                .contentCard(padding: 0)
            } else {
                upNextColumn(items).contentCard(padding: 0)
            }
        }
    }

    private func upNextColumn(_ items: [UpNextItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Divider().padding(.leading, WorkoutRow.dividerInset).padding(.trailing, Theme.Spacing.m)
                }
                upNextRow(item)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func upNextRow(_ item: UpNextItem) -> some View {
        NavigationLink {
            if let record = item.record {
                TrainingDetailView(record: record)
            } else if let planned = item.planned {
                PlannedWorkoutDetailView(workout: planned)
            }
        } label: {
            WorkoutRow(date: item.date, family: item.family, title: item.title,
                       summary: item.summary, checkmark: item.completed)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Up Next item

/// A flattened Up Next entry — either a completed activity or a planned workout —
/// exposing the common fields the shared row needs plus the source for navigation.
private struct UpNextItem: Identifiable {
    let date: Date
    let record: WorkoutRecord?
    let planned: WorkoutRecord?

    init(date: Date, record: WorkoutRecord) {
        self.date = date
        self.record = record
        self.planned = nil
    }
    init(date: Date, planned: WorkoutRecord) {
        self.date = date
        self.record = nil
        self.planned = planned
    }

    var id: String { record.map { "c-\($0.id)" } ?? planned.map { "p-\($0.id)" } ?? UUID().uuidString }
    var completed: Bool { record != nil }
    var family: SportFamily {
        if let record { return SportFamily(sportKey: record.sport) }
        return planned?.family ?? .other
    }
    var title: String { record?.name ?? planned?.name ?? "" }

    /// "{load} · {duration}" — matches the compact mockup row.
    var summary: String {
        if let record {
            var parts: [String] = []
            if let load = record.trainingLoad.label() { parts.append(load) }
            parts.append(durationHM(record.durationMinutes))
            return parts.joined(separator: " · ")
        }
        return planned?.plannedSummaryLine() ?? ""
    }
}
