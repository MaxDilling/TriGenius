import Foundation

// MARK: - Statistics ViewModel
//
// Store-fed state behind every `StatCard` — the Statistics screen and the dashboard's
// Pinned section: one activity fetch per range, then pure Analytics-layer aggregation
// into the shared chart models. Picker changes that don't widen the window (share
// metric, zone sport) recompute from the cached records without re-fetching.

@MainActor
@Observable
final class StatisticsViewModel {

    var range: TimeRange { didSet { load() } }
    var shareMetric: SportShareModel.Metric = .tss { didSet { rebuildShare() } }
    var zoneSport: SportFamily = .run { didSet { rebuildZones() } }
    var weeklyStructure: WeeklyStructure
    /// The cards to load for; nil loads what the Statistics screen shows.
    var cards: [StatCard]?

    /// The running calendar year beside the last, whatever the range; nil before the first
    /// workout ever.
    private(set) var season: SeasonComparison?
    private(set) var pmc: PMCResult?
    /// Actual vs planned fitness over the range, plus the plan just ahead.
    private(set) var ctlTrend = CTLTrendModel(actual: [], planned: [])
    private(set) var plan: ATPPlan?
    private(set) var week: WeekTargets?
    private(set) var share = SportShareModel(metric: .tss, weeks: [])
    private(set) var zones: [ZoneMetric: [Double]] = [:]
    /// Today's bounds, not each workout's own — the range can span a threshold
    /// change, so the card labels them as current (`ZoneDistributionStack`).
    private(set) var zoneBounds: [ZoneMetric: [Double]] = [:]
    private(set) var powerCurve: [PowerCurve.Point] = []
    /// Today's CP/W′ model, whatever the range.
    private(set) var cpModel: PowerCurve.Model?
    /// This week's, whatever the range; nil without strength sets.
    private(set) var muscleVolume: MuscleVolume?
    private(set) var paceCurve = PaceCurve.Curve()
    /// Nil until every run's streams have been read.
    private(set) var gradeAdjustedPaceCurve: PaceCurve.Curve?
    /// The range's GPS tracks; nil until `StreamCache.routes` has delivered them.
    private(set) var routes: [RouteLine]?
    /// Each marker's whole history by key; a marker without data has no entry.
    private(set) var histories: [String: [MetricPoint]] = [:]
    private(set) var metricsLoaded = false

    /// Everything `load` reads besides the range.
    private struct Inputs: Equatable {
        var revision = TrainingDataStore.shared.revision
        var creditFactor = AppSettings.storedCreditFactor()
        var day = Calendar.current.startOfDay(for: .now)
    }
    private var loaded: Inputs?
    private var loadedMetrics: Inputs?
    private var records: [WorkoutRecord] = []
    private var weeks = 0
    private var routeLoad: Task<Void, Never>?
    private var paceLoad: Task<Void, Never>?

    init(weeklyStructure: WeeklyStructure, range: TimeRange = .threeMonths) {
        self.weeklyStructure = weeklyStructure
        self.range = range
    }

    /// Loads what has changed since the last time: the screen appears again with every tab
    /// change and every way back from a detail page.
    func refresh() async {
        let inputs = Inputs()
        if loaded != inputs { load() }
        guard loadedMetrics != inputs else { return }
        await loadMetrics()
        // Leaving the screen cancels the task with markers still open.
        if !Task.isCancelled { loadedMetrics = inputs }
    }

    func load() {
        loaded = Inputs()
        let now = Date()
        let result = PMCEngine.current()
        pmc = result
        plan = ATPEngine.current(pmc: result)
        ctlTrend = CTLTrendModel.around(pmc: result, plan: plan,
                                        from: range.start(now: now) ?? result.points.first?.date, today: now)
        week = WeeklyTargets.thisWeek(weeklyStructure: weeklyStructure, atpPlan: plan,
                                      creditFactor: AppSettings.storedCreditFactor(), today: now)
        weeks = range.weeks(first: result.points.first?.date)
        if cards?.contains(.season) ?? true {
            season = TrainingDataStore.shared.firstWorkoutDate == nil ? nil
                : .current(year: Calendar.current.component(.year, from: now), today: now)
        }
        if cards?.contains(.muscleVolume) ?? true { muscleVolume = TrainingDataStore.shared.muscleVolume(today: now) }
        if cards?.contains(.routes) == true {
            routeLoad?.cancel()
            routeLoad = Task {
                let lines = await StreamCache.routeLines(since: range.start(now: now))
                if !Task.isCancelled, lines != routes { routes = lines }
            }
        }
        if cards?.contains(.paceCurve) ?? true {
            paceCurve = TrainingDataStore.shared.paceCurve(from: range.start(now: now), to: now)
            paceLoad?.cancel()
            paceLoad = Task {
                let curve = await TrainingDataStore.shared.gradeAdjustedPaceCurve(from: range.start(now: now), to: now)
                if !Task.isCancelled { gradeAdjustedPaceCurve = curve }
            }
        }
        guard cards?.contains(where: StatCard.workoutCards.contains) ?? true,
              let windowStart = TrainingVolume.recentWeekStarts(weeks: weeks, today: now).first
        else { return }
        records = TrainingDataStore.shared.activities(from: windowStart, to: now)

        rebuildShare()
        rebuildZones()
        powerCurve = PowerCurve.aggregate(records: records)
        cpModel = PowerCurve.Model(snapshot: TrainingDataStore.shared.latestSnapshot())
    }

    /// The marker histories, which no range change touches.
    func loadMetrics() async {
        let perf = Perf.begin("Statistics.loadMetrics"); defer { Perf.end(perf) }
        let store = TrainingDataStore.shared
        let metrics = PerformanceMetric.all.filter { cards?.contains(.metric($0)) ?? true }
        // An estimated marker shows the value in force now until its series is resolved.
        for metric in metrics where histories[metric.key] == nil {
            histories[metric.key] = store.currentEstimate(metric.key).map { [$0] }
        }
        // All of them start before the first wait, which lasts until the frame is drawn.
        for metric in metrics { store.prewarmSeries(metric.key) }
        // Stored series come first, being one fetch each. The CP posterior's come last: they
        // take a hundred times longer than any other estimate, and no card waits behind them.
        func rank(_ key: String) -> Int {
            PerformanceHistory.cpPosteriorKeys.contains(key) ? 2 : PerformanceHistory.estimatedKeys.contains(key) ? 1 : 0
        }
        for metric in metrics.sorted(by: { rank($0.key) < rank($1.key) }) {
            let points = await store.metricHistory(metric.key)
            histories[metric.key] = points.isEmpty ? nil : points
            Perf.event("markerChart", metric.key)
        }
        metricsLoaded = true
    }

    private func rebuildShare() {
        share = SportShareModel.make(records: records, weeks: weeks, metric: shareMetric)
    }

    private func rebuildZones() {
        let snapshot = TrainingDataStore.shared.latestSnapshot()
        zones = ZoneMetric.allCases.reduce(into: [:]) {
            $0[$1] = ZoneDistribution.aggregate(records: records, metric: $1, family: zoneSport)
        }
        zoneBounds = ZoneMetric.allCases.reduce(into: [:]) {
            $0[$1] = $1.upperBounds(snapshot: snapshot, family: zoneSport)
        }
    }
}
