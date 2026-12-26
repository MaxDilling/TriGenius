import SwiftUI

// MARK: - Statistics
//
// The analysis screen in three views, each answering one question: Fitness (am I fit and
// fresh, and rested), Training (what did I do, and is it balanced), Performance (am I
// actually faster). Every card is a `StatCard`; the route heatmap is an area of its own
// (`AppArea.routes`) and only a card to pin. The segmented control changes the view, the
// menu beside the title the time range, which holds for all three and opens each detail
// page at the same window. All charts render shared `Shared/Charts/` components from
// plain value models; missing data shows as absence, never a fabricated distribution.

struct StatisticsView: View {
    private enum Mode: String, CaseIterable {
        case fitness = "Fitness", training = "Training", performance = "Performance"
    }

    private let weeklyStructure: WeeklyStructure
    @State private var viewModel: StatisticsViewModel
    @AppStorage("statistics.view") private var mode = Mode.fitness
    @State private var showAdd = false

    init(weeklyStructure: WeeklyStructure) {
        self.weeklyStructure = weeklyStructure
        _viewModel = State(initialValue: StatisticsViewModel(weeklyStructure: weeklyStructure))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                switch mode {
                case .fitness: fitness
                case .training: training
                case .performance: performance
                }
            }
            // An empty view would shrink the scroll view with it.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.l)
        }
        // Each view starts at its top.
        .id(mode)
        .overlay { if isEmpty { emptyState } }
        .background(Color.appBackground)
        .navigationTitle("Statistics")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .top) {
            SegmentedPicker("View", selection: $mode, options: Mode.allCases, fill: true, label: \.rawValue)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.s)
        }
        #endif
        .toolbar {
            #if os(macOS)
            SegmentedToolbarItem("View", placement: .principal, selection: $mode,
                                 options: Mode.allCases, label: \.rawValue)
            #endif
            ToolbarItem(placement: .primaryAction) { RangeMenu(range: $viewModel.range) }
        }
        .sheet(isPresented: $showAdd) { ManualMetricEntryView() }
        .task { await viewModel.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in
            Task { await viewModel.refresh() }
        }
        // Not in the store's revision, so `refresh` wouldn't see it.
        .onChange(of: weeklyStructure) {
            viewModel.weeklyStructure = weeklyStructure
            viewModel.load()
        }
    }

    // MARK: Views

    @ViewBuilder private var fitness: some View {
        VStack(spacing: Theme.Spacing.m) {
            if has(.season) { card(.season) }
            if let today = viewModel.pmc?.snapshot {
                SpanGrid {
                    ForEach(StatCard.pmcTiles) {
                        card($0).gridWidth($0.gridWidth(fitnessParts: today.showsStrength))
                    }
                }
            }
            if has(.fitnessPlan) { card(.fitnessPlan) }
        }
        if !markers(.recovery).isEmpty {
            section("Recovery") { MarkerGrid(metrics: markers(.recovery), stats: viewModel) }
        }
    }

    private var training: some View {
        VStack(spacing: Theme.Spacing.m) {
            if has(.weeklyTarget) { card(.weeklyTarget) }
            if hasWorkouts {
                card(.sportShare)
                card(.timeInZone)
            }
            if has(.muscleVolume) { card(.muscleVolume) }
        }
    }

    @ViewBuilder private var performance: some View {
        if hasWorkouts {
            VStack(spacing: Theme.Spacing.m) {
                card(.powerCurve)
                card(.paceCurve)
            }
        }
        if hasWorkouts || !markers(.performance).isEmpty {
            section("Markers") {
                Button { showAdd = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Add performance value")
            } content: {
                if !markers(.performance).isEmpty {
                    MarkerGrid(metrics: markers(.performance), stats: viewModel)
                } else if viewModel.metricsLoaded {
                    Text(Self.noMarkers)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .contentCard()
                }
            }
        }
    }

    private static let noMarkers = "VO₂max, FTP and your threshold values appear here once your data source reports them."

    // MARK: Empty

    private var isEmpty: Bool {
        guard viewModel.metricsLoaded, !hasWorkouts else { return false }
        return switch mode {
        case .fitness: viewModel.pmc?.snapshot == nil && markers(.recovery).isEmpty
        case .training: !has(.weeklyTarget)
        case .performance: markers(.performance).isEmpty
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch mode {
        case .fitness:
            ContentUnavailableView("No fitness data yet", systemImage: "chart.xyaxis.line",
                                   description: Text("Your fitness, fatigue and recovery appear here after a sync."))
        case .training:
            ContentUnavailableView("No workouts yet", systemImage: "chart.bar.xaxis",
                                   description: Text("Your weekly target and how you train appear here after a sync."))
        case .performance:
            ContentUnavailableView {
                Label("No performance values yet", systemImage: "stopwatch")
            } description: {
                Text(Self.noMarkers)
            } actions: {
                Button("Add Value") { showAdd = true }.buttonStyle(.glass)
            }
        }
    }

    // MARK: Parts

    /// Whether there is any workout at all, in whatever range.
    private var hasWorkouts: Bool { viewModel.season != nil }

    private func has(_ card: StatCard) -> Bool { StatCardView.hasData(card, in: viewModel) }

    private func markers(_ group: PerformanceMetric.Group) -> [PerformanceMetric] {
        PerformanceMetric.all.filter { $0.group == group && has(.metric($0)) }
    }

    private func card(_ card: StatCard) -> some View {
        StatCardView(card: card, stats: viewModel).modifier(PinMenu(card: card))
    }

    private func section(_ title: String, @ViewBuilder accessory: () -> some View = { EmptyView() },
                         @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading(title, accessory: accessory)
            content()
        }
    }
}
