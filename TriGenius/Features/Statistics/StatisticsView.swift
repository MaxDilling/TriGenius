import SwiftUI

// MARK: - Statistics
//
// The analysis screen behind the dashboard's "All Stats" link, grouped by the
// question it answers: the season so far (what did I do), Fitness & Form (am I fit and fresh), Plan (am I on plan),
// Training Mix (is my training balanced), Power and Pace Curve, Performance / Recovery
// (am I actually faster) — every card a `StatCard`. One range control beneath the
// navigation bar governs every card below it and opens each detail page at the
// same window. All charts render shared
// `Shared/Charts/` components from plain value models; missing data shows as
// absence, never a fabricated distribution.

struct StatisticsView: View {
    private let weeklyStructure: WeeklyStructure
    @State private var viewModel: StatisticsViewModel
    private var wide = WideLayout()

    init(weeklyStructure: WeeklyStructure) {
        self.weeklyStructure = weeklyStructure
        _viewModel = State(initialValue: StatisticsViewModel(weeklyStructure: weeklyStructure))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                card(.season)

                if let today = viewModel.pmc?.snapshot {
                    section("Fitness & Form") {
                        SpanGrid(columns: wide.isWide ? 4 : nil, spacing: Theme.Spacing.m) {
                            ForEach(StatCard.pmcTiles) {
                                card($0).gridSpan($0.span(wide: wide.isWide, fitnessParts: today.showsStrength))
                            }
                        }
                    }
                }

                if !viewModel.ctlTrend.actual.isEmpty || viewModel.week?.visibleFamilies.isEmpty == false {
                    section("Plan") {
                        card(.fitnessPlan)
                        card(.weeklyTarget)
                    }
                }

                section("Training Mix") {
                    card(.sportShare)
                    card(.timeInZone)
                    card(.muscleVolume)
                }

                card(.powerCurve)
                card(.paceCurve)
                card(.routes)

                PerformanceMetricsSection(stats: viewModel)
            }
            .padding(Theme.Spacing.l)
        }
        .background(Color.appBackground)
        .navigationTitle("Statistics")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .rangeBar($viewModel.range)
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

    private func card(_ card: StatCard) -> some View {
        StatCardView(card: card, stats: viewModel)
    }

    private func section<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading(title)
            content()
        }
    }
}
