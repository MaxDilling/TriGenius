import SwiftUI

// MARK: - Root Tab View

struct RootTabView: View {
    let brain: CoachBrain
    @ObservedObject var memory: CoachMemory
    @ObservedObject var settings: AppSettings
    @Bindable var router: CoachRouter
    let onBackendChanged: () -> Void

    /// First-launch medical disclaimer gate (Guideline 1.4.1).
    @AppStorage("medical_disclaimer_accepted") private var disclaimerAccepted = false
    /// The iPad's own tab bar and sidebar edits; a phone's bar is `AppSettings.shownTabBar`.
    @AppStorage("tab_customization") private var customization: TabViewCustomization
    @Bindable private var live = LiveStrengthController.shared

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hSize
    /// A phone or a narrow iPad window: four tabs of the athlete's choice, and More for
    /// the rest. The idiom counts because a large phone in landscape is regular width.
    private var hasMoreTab: Bool { UIDevice.current.userInterfaceIdiom == .phone || hSize == .compact }
    #else
    private let hasMoreTab = false
    #endif

    private var tabs: [AppArea] {
        hasMoreTab ? settings.shownTabBar : AppArea.wideTabs
    }

    /// Where the selected area is on screen: under More while it has no tab in the bar,
    /// in its own tab once there is no More.
    private var shownTab: CoachRouter.RootTab {
        switch router.selectedTab {
        case .area(let area) where hasMoreTab && !settings.shownTabBar.contains(area): .more
        case .more where !hasMoreTab:
            .area(router.moreArea.flatMap { AppArea.wideTabs.contains($0) ? $0 : nil } ?? .dashboard)
        case let tab: tab
        }
    }

    /// Bring the router in line with `shownTab`, pushing the area it means under More.
    private func settleSelection() {
        let shown = shownTab
        guard shown != router.selectedTab else { return }
        if case .area(let area) = router.selectedTab { router.moreArea = area } else { router.moreArea = nil }
        router.selectedTab = shown
    }

    var body: some View {
        // Through `shownTab`: UIKit traps on a selection without a tab, even for the one
        // update before `settleSelection` runs. An area without a place has no `Tab` at all:
        // reordering `hidden` ones makes UIKit trap on a view controller shared by two tabs.
        TabView(selection: Binding(get: { shownTab }, set: { tab in
            if tab == .area(.calendar), tab == shownTab { router.calendarReselections += 1 }
            router.selectedTab = tab
        })) {
            ForEach(tabs) { area in
                Tab(area.title, systemImage: area.icon, value: CoachRouter.RootTab.area(area)) {
                    NavigationStack { areaView(area) }
                }
                .customizationID(area.rawValue)
                #if os(iOS)
                .customizationBehavior(AppArea.fixedTabs.contains(area) ? .disabled : .automatic, for: .tabBar)
                // Nothing else leads to Settings, so it can't be taken off the sidebar.
                .customizationBehavior(AppArea.fixedTabs.contains(area) || area == .settings ? .disabled : .automatic, for: .sidebar)
                #endif
            }

            if hasMoreTab {
                Tab("More", systemImage: "ellipsis", value: CoachRouter.RootTab.more) {
                    NavigationStack {
                        MoreView(settings: settings, router: router, destination: areaView)
                    }
                }
            }
        }
        .environment(\.hasMoreTab, hasMoreTab)
        .tabViewCustomization($customization)
        .onChange(of: router.selectedTab, initial: true) { settleSelection() }
        .onChange(of: settings.shownTabBar) { settleSelection() }
        .onChange(of: hasMoreTab) { settleSelection() }
        // Tab bar on the phone, sidebar on iPad regular width and macOS — the wide
        // shell the dashboard's column layouts assume.
        .tabViewStyle(.sidebarAdaptable)
        .background { MapWarmUp() }
        // A live strength workout runs over every tab: full screen, or collapsed
        // into the mini bar above the tab bar. The Mac, which has no tab bar,
        // shows it as a sheet that collapses into a floating mini bar.
        #if os(iOS)
        .tabViewBottomAccessory(isEnabled: live.session != nil && !live.isPresented) {
            if let session = live.session {
                LiveStrengthMiniBar(session: session) { live.isPresented = true }
            }
        }
        .fullScreenCover(isPresented: $live.isPresented) { LiveStrengthView() }
        #else
        .sheet(isPresented: $live.isPresented) { LiveStrengthView().frame(minWidth: 460, minHeight: 720) }
        .overlay(alignment: .bottomTrailing) {
            if let session = live.session, !live.isPresented {
                LiveStrengthMiniBar(session: session) { live.isPresented = true }
                    .frame(width: 320, height: Theme.Chrome.pillHeight + Theme.Spacing.s)
                    .glassSurface(cornerRadius: (Theme.Chrome.pillHeight + Theme.Spacing.s) / 2)
                    .padding(Theme.Spacing.l)
            }
        }
        #endif
        .overlay {
            if !router.celebration.isEmpty {
                let milestones = MarkerMilestoneStore.shared
                MilestoneCelebration(
                    milestones: router.celebration,
                    onPlayed: { milestones.markPlayed(router.celebration) },
                    onClose: { router.celebration = [] },
                    onOpen: {
                        router.celebration = []
                        router.openedMilestone = $0
                        milestones.remove($0)
                    }
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: router.celebration.isEmpty)
        .environment(router)
        // The one place the window's size is knowable; sheets read it back
        // through `\.windowSize` to size themselves against it.
        .measuringWindow()
        // Trace marker: aligns the Instruments timeline with each tab switch, so
        // hangs/hitches right after it attribute to that tab's first build + load.
        .onChange(of: router.selectedTab) { old, new in
            Perf.event("tabSwitch", "\(old)→\(new)")
        }
        .sheet(item: $router.openedNews) { news in
            WhatsNewView(news: news) { router.openedNews = nil }
        }
        // Waits for the news: a second sheet over the first would never come up.
        .sheet(isPresented: Binding(get: { router.feedbackWorkoutID != nil && router.openedNews == nil },
                                    set: { if !$0 { router.feedbackWorkoutID = nil } })) {
            if let id = router.feedbackWorkoutID { WorkoutFeedbackPrompt(id: id) }
        }
        .sheet(isPresented: Binding(get: { !disclaimerAccepted }, set: { _ in })) {
            MedicalDisclaimerView { disclaimerAccepted = true }
        }
    }
    /// An area's screen, as a tab's root or pushed from More.
    @ViewBuilder private func areaView(_ area: AppArea) -> some View {
        switch area {
        case .dashboard:
            DashboardView(
                readSources: settings.readSources,
                athleteName: memory.userProfile.name,
                weeklyStructure: memory.weeklyStructure,
                makeBackend: { settings.makeSummaryBackend() },
                settings: settings
            )
        case .coach: CoachChatView(brain: brain, onBackendChanged: onBackendChanged)
        case .calendar: CalendarView()
        case .seasonPlan: ATPView()
        case .statistics: StatisticsView(weeklyStructure: memory.weeklyStructure)
        case .tissueLoad: TissueLoadArea()
        case .settings:
            SettingsView(brain: brain, settings: settings, memory: memory, onBackendChanged: onBackendChanged)
        case .library: TemplateLibraryView(date: .now, isPresented: .constant(true))
        case .routes: RouteHeatDetailView(range: .oneYear)
        case .performance: PerformanceSettingsView(settings: settings)
        case .yearReview: SeasonProgressView(year: YearReview.featuredYear(on: .now))
        }
    }
}

extension EnvironmentValues {
    /// Whether the layout has a More tab, and with it a tab bar to configure.
    @Entry var hasMoreTab = false
}
