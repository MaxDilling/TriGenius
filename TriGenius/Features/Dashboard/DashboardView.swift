import SwiftUI
import Combine

// MARK: - Dashboard View
//
// The athlete's home screen. A `ScreenHeader` greeting the athlete by name with the plan
// line (current ATP period + countdown to the next A event → Plan page) under it, a
// `MarkerMilestoneCard` once an improved marker had its `MilestoneCelebration`, then the `DashboardSection` blocks in the
// athlete's configured order/visibility (`AppSettings.dashboardLayout`):
//   • Up Next: the next four workouts — today's completed, then upcoming
//     planned — one row per workout → its detail screen.
//   • This Week: the rings and what is missing in one sentence, with `AppSettings.gamification`
//     the streak and the squirrel → ThisWeekView, or the planner when nothing is planned.
//   • Pinned: the athlete's pick of `StatCard`s (`AppSettings.pinnedCards`), each
//     opening its own detail; the heading's "All Stats" → StatisticsView.
//   • Trends: what has left its usual level (`Trend`) → the marker's page or the calendar's list.
//   • Tissue Load: the structural load card → its grid / group detail.
//   • AI insight: the coach's one-line read on the week → chat, prefilled.
//
// A long press on any card, or "Edit Dashboard" beneath them, starts the edit mode of
// `DashboardEditing.swift`; its "+" opens what isn't on the dashboard as a sheet.
//
// Everything that leads somewhere carries a `Chevron`.
//
// Everything reads from the local DB via DashboardViewModel (source-agnostic).

struct DashboardView: View {
    let readSources: Set<DataSource>
    var athleteName: String?
    let weeklyStructure: WeeklyStructure
    let makeBackend: () -> LLMBackend
    @ObservedObject var settings: AppSettings

    @Environment(CoachRouter.self) private var router
    @State private var viewModel = DashboardViewModel()
    @State private var tissueMode: TissueCardMode = .sevenDays
    @State private var showsTissueGrid = false
    /// The group a tapped Tissue Load row opens.
    @State private var selectedGroup: TissueGroup?
    @State private var isEditing = false
    @State private var drag: SectionDrag?
    @State private var lifted = LiftedPosition()
    /// The section dropped last.
    @State private var landed: DashboardSection?
    @State private var frames = SectionFrames()
    /// The last year whose story was watched or waved off here.
    @AppStorage("year_story_done") private var doneStory = 0
    @State private var showsLayout = false
    @State private var showsWeekPlan = false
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
            trendsEnabled: settings.isVisible(.trends),
            thisWeekEnabled: settings.isVisible(.thisWeek),
            pinnedCards: settings.pinnedCards
        )
    }

    var body: some View {
        @Bindable var router = router
        page
        .task(id: moment) {
            // The screen settles first.
            guard let moment, (try? await Task.sleep(for: .seconds(0.6))) != nil else { return }
            switch moment {
            case .news:
                (router.openedNews, router.news) = (router.news, nil)
                WhatsNew.markSeen()
            case .celebration:
                router.celebration = milestones.milestones
            }
        }
        .navigationDestination(item: $router.openedMilestone) { milestone in
            if let metric = PerformanceMetric.metric(for: milestone.key) {
                MetricDetailDestination(metric: metric, range: .reaching(milestone.since))
            }
        }
        .navigationDestination(isPresented: $showsTissueGrid) {
            if let input = viewModel.tissueInput {
                TissueLoadScreen(input: input, onAskCoach: { router.ask($0) })
            }
        }
        .navigationDestination(item: $selectedGroup) { group in
            if let input = viewModel.tissueInput, let detail = TissueGroupDetailModel.make(group: group, input: input) {
                TissueGroupDetail(model: detail, onAskCoach: { router.ask($0) })
            }
        }
        #if os(iOS)
        .hidesNavigationBar()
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
        // Toggling the AI summary on/off (Settings → Dashboard Layout) — generate or
        // clear the insight without a full sync. Watches only this section's
        // visibility, not the whole layout, so a mere reorder never re-loads.
        .onChange(of: settings.isVisible(.aiInsight)) {
            Task { await viewModel.load(context: context) }
        }
        .onChange(of: settings.showsTissueLoad) {
            Task { await viewModel.load(context: context) }
        }
        .onChange(of: settings.isVisible(.trends)) { viewModel.loadTrends(context: context) }
        .onChange(of: settings.isVisible(.thisWeek)) { viewModel.loadThisWeek(context: context) }
        .onChange(of: settings.pinnedCards) { old, new in
            if !Set(new).isSubset(of: old) { Task { await viewModel.loadPinned(context: context) } }
        }
        .sheet(isPresented: $showsWeekPlan) { WeekPlanSheet() }
        .sheet(isPresented: $showsLayout) {
            NavigationStack {
                DashboardLayoutView(settings: settings, addsOnly: true)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showsLayout = false } }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 640)
            #endif
        }
    }

    /// The scrolling content and its edit mode.
    private var page: some View {
        ScrollViewReader { proxy in
            scrollingPage(proxy)
        }
    }

    private func scrollingPage(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(spacing: Theme.Spacing.xl) {
                if viewModel.isLoading && viewModel.stats.pmc == nil {
                    ProgressView("Loading…").padding(.top, 60)
                } else {
                    if let error = viewModel.errorMessage {
                        Text(error).font(.caption).foregroundStyle(Theme.Palette.danger)
                    }
                    if !isEditing { header }
                    milestoneCard
                    yearStoryCard
                    sections
                    if !isEditing {
                        Button("Edit Dashboard") { isEditing = true }
                            .buttonStyle(.glass)
                    }
                }
            }
            .padding(Theme.Spacing.l)
            .animation(.snappy, value: milestones.milestones)
            .animation(.snappy, value: milestones.hasPlayed)
        }
        .safeAreaBar(edge: .top) {
            if isEditing {
                ScreenHeader("Edit Dashboard") { editControls }
                    .padding(.horizontal)
                    .padding(.vertical, Theme.Spacing.s)
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: isEditing)
        // On the scroll view, not on the stacks inside it: there the dropped card flies
        // off by the scroll offset before it lands.
        .reorderContainer(for: StatCard.self) { move in
            withAnimation(.snappy) {
                settings.pinnedCards.move(move.sources, before: move.target, isShown: shownCards.contains)
            }
        }
        .overlay(alignment: .top) { liftedSection }
        .onChange(of: drag == nil) {
            // Pinned unfolds again and must not push the dropped section off the screen.
            guard drag == nil, let landed else { return }
            withAnimation(.snappy) { proxy.scrollTo(landed.id, anchor: .center) }
        }
        .coordinateSpace(.named(Self.space))
        .sensoryFeedback(.impact(weight: .medium), trigger: drag?.section) { $1 != nil }
        .sensoryFeedback(.selection, trigger: drag?.order) { $0 != nil && $1 != nil }
        .background(Color.appBackground)
        .sensoryFeedback(.impact, trigger: isEditing)
        .onAppear { isOnScreen = true }
        .onDisappear {
            isOnScreen = false
            isEditing = false
        }
        .onChange(of: scenePhase) { if scenePhase == .background { isEditing = false } }
        .onChange(of: isEditing) {
            guard !isEditing else { return }
            landed = nil
            drag = nil
        }
    }

    private var sections: some View {
        ForEach(drag?.order ?? visibleSections) { section in
            sectionView(section)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                    frames.frames[section] = $0
                }
                .animation(nil) { $0.opacity(drag?.section == section ? 0 : 1) }
        }
    }

    private var visibleSections: [DashboardSection] {
        settings.dashboardLayout.map(\.section).filter(isShown)
    }

    /// Without content a section is left out, or its gap would stay.
    private func isShown(_ section: DashboardSection) -> Bool {
        guard settings.isVisible(section) else { return false }
        return switch section {
        case .thisWeek: viewModel.thisWeek != nil
        case .trends: !viewModel.trends.isEmpty
        case .tissueLoad: viewModel.tissueCard != nil
        case .aiInsight: viewModel.insight?.isEmpty == false
        case .upNext, .pinned: true
        }
    }

    // MARK: Moving a section

    private nonisolated static let space = "dashboard"

    @ViewBuilder private var liftedSection: some View {
        if let drag {
            sectionView(drag.section)
                .padding(.horizontal, Theme.Spacing.l)
                .scaleEffect(drag.isLanding ? 1 : 1.03)
                .shadow(color: .black.opacity(drag.isLanding ? 0 : 0.2), radius: 16, y: 8)
                .modifier(FollowsFinger(position: lifted))
                .allowsHitTesting(false)
                .transition(.identity)
        }
    }

    private func dragSection(_ section: DashboardSection, to location: CGPoint) {
        guard var drag else {
            guard let frame = frames.frames[section] else { return }
            lifted.top = frame.minY
            withAnimation(.snappy) {
                // The press that starts the edit mode may leave the section cut shorter
                // than where the finger is.
                let grab = min(max(location.y - frame.minY, 0), frame.height)
                self.drag = SectionDrag(section: section, order: visibleSections, grab: grab, start: location.y - grab)
            }
            return
        }
        guard drag.section == section, !drag.isLanding else { return }
        lifted.top = location.y - drag.grab
        drag.reorder(top: lifted.top, frames: frames.frames)
        guard drag != self.drag else { return }
        withAnimation(.snappy) { self.drag = drag }
    }

    private func dropSection() {
        guard let drag, !drag.isLanding else { return }
        let next = drag.order.drop { $0 != drag.section }.dropFirst().first
        settings.dashboardLayout.move([drag.section], before: next, isShown: { isShown($0.section) })
        landed = drag.section == .pinned ? nil : drag.section
        withAnimation(.snappy(duration: 0.3)) {
            self.drag?.isLanding = true
            if let slot = frames.frames[drag.section] { lifted.top = slot.minY }
        } completion: {
            withAnimation(.snappy) { self.drag = nil }
        }
    }

    private func sectionHandle(_ section: DashboardSection, hold: TimeInterval = 0.3) -> some ViewModifier {
        SectionHandle(isEditing: $isEditing, hold: hold, space: Self.space,
                      onChange: { dragSection(section, to: $0) }, onEnd: dropSection)
    }

    /// A section's heading, with its handle while editing.
    private func heading<Accessory: View>(_ section: DashboardSection,
                                          @ViewBuilder accessory: () -> Accessory = { EmptyView() }) -> some View {
        SectionHeading(section.displayName) {
            if isEditing {
                SectionGrip().modifier(sectionHandle(section, hold: 0))
                    // No taller than the heading, which would push the cards down.
                    .padding(.vertical, -Theme.Spacing.s)
            } else {
                accessory()
            }
        }
    }

    /// Renders one configurable dashboard section (order + visibility come from
    /// `AppSettings.dashboardLayout`; the header stays fixed above them).
    @ViewBuilder private func sectionView(_ section: DashboardSection) -> some View {
        switch section {
        case .upNext: upNext.modifier(sectionHandle(section))
        case .thisWeek: thisWeek.modifier(sectionHandle(section))
        case .pinned: pinned
        case .trends: trends.modifier(sectionHandle(section))
        case .tissueLoad: tissueLoad.modifier(sectionHandle(section))
        case .aiInsight: aiInsightCard.modifier(sectionHandle(section))
        }
    }

    /// A section's card while editing: enough to tell it by, short enough that all
    /// sections fit a phone screen.
    private static let editingHeight: CGFloat = 120

    private func hide(_ section: DashboardSection) {
        guard let index = settings.dashboardLayout.firstIndex(where: { $0.section == section }) else { return }
        withAnimation(.snappy) { settings.dashboardLayout[index].isVisible = false }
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
            ScreenHeader(greeting) {}
            if let plan = viewModel.stats.plan, !plan.weeks.isEmpty {
                NavigationLink { ATPView() } label: { TrainingPlanBanner(plan: plan) }
                    .buttonStyle(.plain)
            }
        }
    }

    private var editControls: some View {
        Group {
            Button { showsLayout = true } label: {
                Image(systemName: "plus").font(.title3).headerSegment()
            }
            .accessibilityLabel("Add Cards")
            .headerPill()
            Button { isEditing = false } label: {
                Text("Done").font(.body.weight(.semibold)).headerSegment()
            }
            .keyboardShortcut(.cancelAction)
            .headerPill()
        }
        .buttonStyle(.plain)
    }

    private var greeting: String {
        if let name = athleteName, !name.isEmpty { return "Hi \(name)" }
        return "Hi there"
    }

    // MARK: Moments

    private enum Moment { case news, celebration }

    /// What comes over the dashboard next, one at a time and only while nothing else is in
    /// front of the athlete: what an update brought, then the improvements to celebrate.
    private var moment: Moment? {
        guard router.celebration.isEmpty, router.openedNews == nil, router.feedbackWorkoutID == nil,
              isOnScreen, scenePhase == .active, router.selectedTab == .area(.dashboard),
              !showsLayout, !showsWeekPlan, !isEditing, drag == nil,
              !LiveStrengthController.shared.isPresented else { return nil }
        if router.news != nil { return .news }
        return !milestones.hasPlayed && !milestones.milestones.isEmpty ? .celebration : nil
    }

    @ViewBuilder private var milestoneCard: some View {
        if milestones.hasPlayed, !milestones.milestones.isEmpty, !isEditing {
            MarkerMilestoneCard(milestones: milestones.milestones) { milestone in
                router.openedMilestone = milestone
                milestones.remove(milestone)
            }
            .transition(.opacity.combined(with: .scale(0.96)))
        }
    }

    @ViewBuilder private var yearStoryCard: some View {
        if let year = YearReview.featuredYear(on: .now), doneStory != year, !isEditing,
           let first = TrainingDataStore.shared.firstWorkoutDate, Calendar.current.component(.year, from: first) <= year {
            YearStoryCard(year: year) { withAnimation(.snappy) { doneStory = year } }
                .transition(.opacity.combined(with: .scale(0.96)))
        }
    }

    // MARK: Pinned

    /// Only cards with data: `reorderable()` gives an empty one a cell all the same.
    private var shownCards: [StatCard] {
        settings.pinnedCards.filter { StatCardView.hasData($0, in: viewModel.stats) }
    }

    private var pinned: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            heading(.pinned) {
                NavigationLink { StatisticsView(weeklyStructure: weeklyStructure) } label: {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text("All Stats").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                        Chevron()
                    }
                }
                .buttonStyle(.plain)
            }
            // Below it, a press lifts a card.
            .modifier(sectionHandle(.pinned))
            let stats = viewModel.stats
            if stats.pmc?.snapshot == nil {
                Text("No training-load data yet. Sync your activities to see CTL / ATL / TSB.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .contentCard()
            }
            SpanGrid(overhang: RemoveBadge.overhang, fillsLines: !isEditing) {
                ForEach(shownCards) { card in
                    StatCardView(card: card, stats: stats, markerRange: .threeMonths)
                        .editableCard(isEditing) { withAnimation(.snappy) { settings.togglePin(card) } }
                        .padding(RemoveBadge.overhang)
                        .contentShape(.dragPreview, EditedCardShape(isEditing: isEditing, cornerRadius: Theme.Radius.l))
                        .gridWidth(card.gridWidth(fitnessParts: stats.pmc?.snapshot?.showsStrength == true))
                }
                .reorderable()
            }
            .modifier(HoldToEdit(isEditing: $isEditing))
            // Every section short, so any place is in reach without scrolling.
            .cutShort(drag == nil ? nil : Self.editingHeight, surface: .appBackground)
            // The part cut off still takes touches: folding up, it slides under the finger
            // that holds a section, and the system would lift that card instead.
            .allowsHitTesting(drag == nil)
        }
    }

    // MARK: This Week

    @ViewBuilder private var thisWeek: some View {
        if let (streak, message) = viewModel.thisWeek {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if isEditing { heading(.thisWeek) }
                ThisWeekCard(week: viewModel.stats.week, streak: streak, message: message, isPlayful: settings.gamification,
                             onPlan: settings.canCoachAnswer ? { showsWeekPlan = true } : nil)
                    .editableCard(isEditing, editingHeight: Self.editingHeight) { hide(.thisWeek) }
            }
        }
    }

    // MARK: Trends

    private var trends: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            heading(.trends)
            TrendsGrid(trends: viewModel.trends)
                .editableCard(isEditing, editingHeight: Self.editingHeight) { hide(.trends) }
        }
    }

    // MARK: Tissue Load

    // A row opens its group — a conflict row's detail explains the spike and links
    // the session; the rest of the card opens the Tissue Load screen.
    @ViewBuilder private var tissueLoad: some View {
        if let model = viewModel.tissueCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                heading(.tissueLoad)
                // Wide layouts have the room for the whole grid, so they skip the
                // card's edit down to three rows.
                TissueLoadCard(mode: $tissueMode, model: model, chronic: viewModel.tissueChronic,
                               grid: wide.isWide ? viewModel.tissueGrid : nil,
                               onSelect: { selectedGroup = $0 },
                               onAskCoach: { router.openChat(prefill: $0) })
                    .contentShape(Rectangle())
                    .onTapGesture { showsTissueGrid = true }
                    .editableCard(isEditing, editingHeight: Self.editingHeight) { hide(.tissueLoad) }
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
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if isEditing { heading(.aiInsight) }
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
                .editableCard(isEditing, editingHeight: Self.editingHeight) { hide(.aiInsight) }
            }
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
            heading(.upNext)

            let items = upNextItems
            VStack(spacing: 0) {
                if items.isEmpty {
                    Text("No workouts logged or planned.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.Spacing.l)
                } else if wide.isWide, items.count > 3 {
                    // Split in halves rather than interleaved: the agenda is date-sorted,
                    // so each column stays chronological on its own.
                    let split = (items.count + 1) / 2
                    HStack(alignment: .top, spacing: 0) {
                        upNextColumn(Array(items.prefix(split)))
                        Divider()
                        upNextColumn(Array(items.dropFirst(split)))
                    }
                } else {
                    upNextColumn(items)
                }
                if let sleep = viewModel.sleepSignal {
                    noteRow("bed.double", title: "Short night", detail: sleep.message) {
                        router.openChat(prefill: sleep.followUpPrompt ?? "")
                    }
                }
                if let hint = tissueHint {
                    noteRow(AppArea.tissueLoad.icon, title: "Tissue Load", detail: hint.message) {
                        router.openChat(prefill: hint.followUpPrompt)
                    }
                }
                freeDaysRow
            }
            .contentCard(padding: 0)
            .editableCard(isEditing, editingHeight: Self.editingHeight) { hide(.upNext) }
        }
    }

    /// Left to the Tissue Load card while that already flags the session.
    private var tissueHint: TissueHint? {
        guard let hint = viewModel.tissueHint else { return nil }
        let flagged = viewModel.tissueInput?.conflicts.contains { $0.session.recordId == hint.session.recordId } ?? false
        return flagged && visibleSections.contains(.tissueLoad) ? nil : hint
    }

    /// The free days of the coming week: the offer to plan them, and what became of the
    /// automatic planning. Without an AI there is nothing to offer.
    @ViewBuilder private var freeDaysRow: some View {
        let planner = WeekPlanner.shared
        if planner.isFilling {
            noteRow(nil, title: "Planning your free days…", detail: nil, action: nil)
        } else if let slots = viewModel.freeDays?.slots, !slots.isEmpty,
                  settings.canCoachAnswer || planner.automaticFailure != nil {
            noteRow("calendar.badge.plus",
                    title: slots.count == 1 ? "Plan your free day" : "Plan \(slots.count) free days",
                    detail: planner.automaticFailure
                        ?? slots.map { $0.date.formatted(.dateTime.weekday(.abbreviated)) }.formatted(.list(type: .and))) {
                showsWeekPlan = true
            }
        }
    }

    /// A line under the workouts, its icon in their date column; without one it is busy.
    private func noteRow(_ icon: String?, title: String, detail: String?, action: (() -> Void)?) -> some View {
        Button { action?() } label: {
            HStack(spacing: Theme.Spacing.m) {
                Group {
                    if let icon { Image(systemName: icon).foregroundStyle(.tint) } else { ProgressView().controlSize(.small) }
                }
                .modifier(WorkoutRow.DateColumnWidth())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if action != nil { Chevron() }
            }
            .padding(.vertical, Theme.Spacing.m)
            .padding(.horizontal, Theme.Spacing.l)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .overlay(alignment: .top) {
            WorkoutRow.Separator()
        }
    }

    private func upNextColumn(_ items: [UpNextItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    WorkoutRow.Separator()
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

private extension ReorderDifference {
    /// The item to insert before; nil at the end.
    var target: ItemID? {
        if case .before(let id) = destination.position { id } else { nil }
    }
}
