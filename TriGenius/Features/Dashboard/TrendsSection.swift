import SwiftUI

// MARK: - Trends
//
// The dashboard's trends: every daily signal and training volume whose recent average has
// left the time before it (`Trend`), the clearest first. Without one the section is gone.

extension Trend {
    /// The daily signals that can show a trend. The performance markers are no daily
    /// readings: they move in steps, which their tiles and the celebrations tell.
    private static let dailyKeys = ["resting_hr", "hrv_overnight", "sleep_score", "sleep_duration_h", "weight_kg"]

    /// Today's trends from the store. `isSynced` says whether the last full week is known
    /// to be complete; until then nothing is said about volume.
    @MainActor
    static func current(isSynced: Bool, today: Date = .now) -> [Trend] {
        let perf = Perf.begin("Trend.current"); defer { Perf.end(perf) }
        let store = TrainingDataStore.shared
        let start = Calendar.current.date(byAdding: .day, value: -Periods.days.count, to: today) ?? today
        let daily = dailyKeys.compactMap(PerformanceMetric.metric(for:)).compactMap { metric in
            Trend.daily(metric.key, points: store.storedHistory(metric.key, since: start), minChange: metric.minDelta, today: today)
        }
        var volumes: [Trend] = []
        if isSynced {
            let items = store.activityListItems(since: volumeStart(today: today))
            let first = store.firstWorkoutDate
            volumes = ([nil] + SportFamily.triathlon.map(Optional.some)).compactMap {
                Trend.volume($0, items: items, firstWorkout: first, today: today)
            }
        }
        return (daily + volumes)
            .filter { $0.format($0.change.before) != $0.format($0.change.recent) }
            .sorted { $0.change.certainty > $1.change.certainty }
    }

    @MainActor
    func format(_ value: Double) -> String {
        switch subject {
        case .metric(let key):
            guard let metric = PerformanceMetric.metric(for: key) else { return "" }
            return metric.unit.isEmpty ? metric.format(value) : "\(metric.format(value)) \(metric.unit)"
        case .volume(nil): return durationHM(value) + "/wk"
        case .volume(let sport?): return sport.distanceLabel(value, decimals: 1) + "/wk"
        }
    }

    var sentence: String {
        let isMore = change.isRise
        let what = switch subject {
        case .metric("resting_hr"): "Your resting heart rate was \(isMore ? "higher" : "lower")"
        case .metric("hrv_overnight"): "Your overnight HRV was \(isMore ? "higher" : "lower")"
        case .metric("sleep_score"): "Your sleep score was \(isMore ? "higher" : "lower")"
        case .metric("sleep_duration_h"): "You slept \(isMore ? "longer" : "less")"
        case .metric: "You weighed \(isMore ? "more" : "less")"
        case .volume(nil): "You trained \(isMore ? "more" : "less")"
        case .volume(.swim): "You swam \(isMore ? "more" : "less")"
        case .volume(.bike): "You rode \(isMore ? "more" : "less")"
        case .volume: "You ran \(isMore ? "more" : "less")"
        }
        if case .volume = subject { return "\(what) in the last \(periods.recent) full weeks." }
        return "\(what) over the last \(periods.recent) days."
    }
}

struct TrendsGrid: View {
    let trends: [Trend]
    @Environment(CoachRouter.self) private var router
    private var wide = WideLayout()
    @State private var showsAll = false

    init(trends: [Trend]) { self.trends = trends }

    private static let collapsedCount = 3

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            SpanGrid(columns: wide.isWide ? 3 : 1, spacing: Theme.Spacing.m) {
                ForEach(showsAll ? trends : Array(trends.prefix(Self.collapsedCount))) { link($0) }
            }
            if trends.count > Self.collapsedCount {
                Button(showsAll ? "Show Less" : "Show \(trends.count - Self.collapsedCount) More") {
                    withAnimation(.snappy) { showsAll.toggle() }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.glass)
            }
        }
    }

    @ViewBuilder private func link(_ trend: Trend) -> some View {
        switch trend.subject {
        case .metric(let key):
            if let metric = PerformanceMetric.metric(for: key) {
                NavigationLink { MetricDetailDestination(metric: metric, range: .threeMonths) } label: {
                    card(trend, title: metric.title, color: metric.accent, isAmount: key == "sleep_duration_h")
                }
                .buttonStyle(.plain)
            }
        case .volume(let sport):
            Button { router.openActivities(sport.map(ActivityFilter.sport) ?? .all) } label: {
                card(trend, title: sport.map { "\($0.displayName) distance" } ?? "Training time",
                     color: sport?.color ?? Theme.Palette.fitness, isAmount: true)
            }
            .buttonStyle(.plain)
        }
    }

    private func card(_ trend: Trend, title: String, color: Color, isAmount: Bool) -> some View {
        TrendCard(trend: trend, title: title, color: color, sentence: trend.sentence,
                  format: trend.format, isAmount: isAmount)
    }
}
