import SwiftUI

// MARK: - Chart chat cards
//
// The coach's token-requested stat cards. Each card loads its data in `.task`
// through exactly the builders the Dashboard/Statistics screens use, so a
// chart in chat can never disagree with the same chart elsewhere.

// MARK: Metric trend

struct MetricChatCard: View {
    let key: String
    let months: Int

    @State private var points: [MetricPoint] = []
    @State private var loaded = false

    var body: some View {
        if let metric = PerformanceMetric.metric(for: key) {
            Group {
                if !points.isEmpty || !loaded {
                    MetricCard(metric: metric, points: points, range: .covering(months: months))
                        .coachAccent()
                } else {
                    ChartChatCard(title: metric.title) {
                        NoChartData(text: "No \(metric.title) data yet.")
                    }
                }
            }
            .task {
                points = TrainingDataStore.shared.metricHistory(key)
                loaded = true
            }
        }
    }
}

// MARK: CTL trend (fitness vs ATP plan)

struct CTLTrendChatCard: View {
    @State private var model: CTLTrendModel?

    var body: some View {
        Group {
            if let model, !(model.actual.isEmpty && model.planned.isEmpty) {
                FitnessVsPlanCard(model: model).coachAccent()
            } else {
                ChartChatCard(title: CTLTrendModel.title) {
                    if model != nil { NoChartData(text: "No fitness data yet.") } else { ChartLoading() }
                }
            }
        }
        .task {
            let pmc = PMCEngine.current()
            model = CTLTrendModel.around(pmc: pmc, planCurve: ATPEngine.current(pmc: pmc)?.planCurve ?? [])
        }
    }
}

// MARK: Ramp rate

struct RampRateChatCard: View {
    let weeks: Int

    @State private var model: RampRateModel?

    var body: some View {
        ChartChatCard(title: "Weekly fitness change") {
            if let model, !model.weeks.isEmpty {
                RampRateChart(model: model)
            } else if model != nil {
                NoChartData(text: "No fitness data yet.")
            } else {
                ChartLoading()
            }
        }
        .task {
            let pmc = PMCEngine.current()
            let plan = ATPEngine.current(pmc: pmc)
            model = RampRateModel(
                weeks: RampRate.weeklySeries(points: pmc.endurancePoints, weeks: weeks),
                planned: RampRate.weeklySeries(points: plan?.planCurve ?? [], weeks: weeks),
                maxRampRate: plan?.maxRampRate
            )
        }
    }
}

// MARK: Sport share

struct SportShareChatCard: View {
    let metric: SportShareModel.Metric
    let weeks: Int

    @State private var model: SportShareModel?

    var body: some View {
        ChartChatCard(title: "Sport distribution") {
            if let model, !model.totals.isEmpty {
                SportShareChart(model: model)
            } else if model != nil {
                NoChartData(text: "No workouts in this period.")
            } else {
                ChartLoading()
            }
        }
        .task {
            let now = Date()
            guard let start = TrainingVolume.recentWeekStarts(weeks: weeks, today: now).first else { return }
            model = SportShareModel.make(records: TrainingDataStore.shared.activities(from: start, to: now),
                                         weeks: weeks, metric: metric)
        }
    }
}

// MARK: Time in zone

struct ZonesChatCard: View {
    let sport: SportFamily
    let weeks: Int

    @State private var zones: [ZoneMetric: [Double]] = [:]
    @State private var bounds: [ZoneMetric: [Double]] = [:]
    @State private var loaded = false

    var body: some View {
        ChartChatCard(title: "\(sport.displayName) time in zone") {
            ZoneDistributionStack(seconds: zones, bounds: bounds, boundsNote: "current thresholds")
            if loaded, ZoneDistributionStack.isEmpty(zones) {
                NoChartData(text: "No zone data in this period.")
            }
        }
        .task {
            let now = Date()
            guard let start = TrainingVolume.recentWeekStarts(weeks: weeks, today: now).first else { return }
            let records = TrainingDataStore.shared.activities(from: start, to: now)
            zones = ZoneMetric.allCases.reduce(into: [:]) {
                $0[$1] = ZoneDistribution.aggregate(records: records, metric: $1, family: sport)
            }
            let snapshot = TrainingDataStore.shared.latestSnapshot()
            bounds = ZoneMetric.allCases.reduce(into: [:]) {
                $0[$1] = $1.upperBounds(snapshot: snapshot, family: sport)
            }
            loaded = true
        }
    }
}

// MARK: Shared chrome

private struct ChartChatCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        content.cardTitle(title).contentCard().coachAccent()
    }
}

private struct NoChartData: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }
}

private struct ChartLoading: View {
    var body: some View {
        ProgressView().frame(maxWidth: .infinity, minHeight: 120)
    }
}
