import Foundation

// MARK: - Performance Management Chart (PMC) Engine
//
// GOAL.md: compute CTL (Fitness, 42-day EWMA), ATL (Fatigue, 7-day EWMA) and
// TSB (Form) from the daily load stored in the local database: TSS from endurance,
// points (or heart-rate TSS) from strength (`StrengthPoints`). The two are averaged side by side and the
// headline is their sum, which equals averaging their total.
//
// Standard TrainingPeaks model, exponentially-weighted moving averages:
//   CTL_today = CTL_yest + (TSS_today − CTL_yest) · (1 − e^(−1/42))
//   ATL_today = ATL_yest + (TSS_today − ATL_yest) · (1 − e^(−1/7))
//   TSB_today = CTL_yest − ATL_yest        (Form = yesterday's fitness − fatigue)
//
// Note: CTL needs a long warm-up (>42 days) to be meaningful. We compute over
// ALL available history and return the full series; callers slice the window
// they need. Deeper historical backfill (e.g. via the `garmin-health-data` lib)
// will improve early-history accuracy.

/// CTL, ATL and TSB of one kind of load on one day.
nonisolated struct PMCValues: Sendable {
    var ctl = 0.0   // Fitness
    var atl = 0.0   // Fatigue
    var tsb = 0.0   // Form

    /// One day of the EWMA. Form is the morning's: yesterday's fitness − fatigue.
    mutating func advance(load: Double) {
        tsb = ctl - atl
        ctl += (load - ctl) * (1 - exp(-1 / PMCEngine.ctlTimeConstant))
        atl += (load - atl) * (1 - exp(-1 / PMCEngine.atlTimeConstant))
    }
}

/// One day of the PMC: the total, and the two parts it is the sum of.
nonisolated struct PMCPoint: Identifiable, Sendable {
    let date: Date
    /// From TSS.
    let endurance: PMCValues
    /// From strength points, and the TSS of strength without recorded sets.
    var strength = PMCValues()

    var ctl: Double { endurance.ctl + strength.ctl }
    var atl: Double { endurance.atl + strength.atl }
    var tsb: Double { endurance.tsb + strength.tsb }
    var id: Date { date }

    /// Whether strength is worth naming beside the total: from a whole point on, so its
    /// part of `shown` is never 0.
    var showsStrength: Bool { strength.ctl >= 1 }

    /// The total and its parts as whole numbers that add up: strength is what the
    /// rounded endurance leaves of the rounded total.
    func shown(_ metric: (PMCValues) -> Double) -> (total: Int, endurance: Int, strength: Int) {
        let total = Int((metric(endurance) + metric(strength)).rounded())
        let endurance = Int(metric(endurance).rounded())
        return (total, endurance, total - endurance)
    }
}

extension PMCPoint {
    /// A day of endurance alone.
    init(date: Date, ctl: Double, atl: Double, tsb: Double) {
        self.init(date: date, endurance: PMCValues(ctl: ctl, atl: atl, tsb: tsb))
    }
}

struct PMCResult: Sendable {
    /// The full computed history, ascending — callers slice the range they need
    /// (the dashboard shows the last weeks; the detail view offers 30D/90D/1Y).
    let points: [PMCPoint]
    /// TrainingPeaks-style forward projection: CTL / ATL / TSB continued past
    /// today from planned-but-not-yet-completed workouts, ascending (one point per
    /// day after today). Empty when nothing is scheduled ahead. Rendered as a
    /// faded/dashed continuation of the historic curve.
    let forecast: [PMCPoint]
    /// Most recent day's values.
    let snapshot: PMCPoint?
    /// The daily load the curve was computed from, so a reader that needs both
    /// doesn't fetch it again.
    let dailyLoad: [DailyLoad]

    /// `points` with their endurance part alone — what the season plan, its curves and
    /// the ramp rate read.
    var endurancePoints: [PMCPoint] { points.map { PMCPoint(date: $0.date, endurance: $0.endurance) } }
    var enduranceForecast: [PMCPoint] { forecast.map { PMCPoint(date: $0.date, endurance: $0.endurance) } }

    /// How much of today's strength Fitness comes from heart rate, in whole points: the
    /// EWMA of the strength TSS alone, which the average of the sum contains.
    var strengthFromHeartRate: Int {
        let fromHeartRate = dailyLoad.filter { $0.load.strengthTSS > 0 }
            .map { DailyLoad(date: $0.date, load: TrainingLoad(strengthTSS: $0.load.strengthTSS)) }
        guard let last = points.last, !fromHeartRate.isEmpty,
              let part = PMCEngine.compute(dailyLoad: fromHeartRate, today: last.date).snapshot else { return 0 }
        return min(Int(part.strength.ctl.rounded()), last.shown(\.ctl).strength)
    }

    /// The value `days` ago (closest point at/before that date), for deltas.
    func value(daysAgo days: Int, _ metric: (PMCPoint) -> Double) -> Double? {
        guard let last = points.last else { return nil }
        let cal = Calendar.current
        guard let target = cal.date(byAdding: .day, value: -days, to: last.date) else { return nil }
        return points.last(where: { $0.date <= target }).map(metric)
    }

    /// Rounded change over `days` — 0 where the history doesn't reach back that far.
    func delta(daysAgo days: Int, _ metric: (PMCPoint) -> Double) -> Int {
        guard let now = points.last.map(metric),
              let then = value(daysAgo: days, metric) else { return 0 }
        return Int((now - then).rounded())
    }
}

enum PMCEngine {

    nonisolated static let ctlTimeConstant = 42.0
    nonisolated static let atlTimeConstant = 7.0

    /// Pure computation. `dailyLoad` may have gaps; missing days count as no load.
    static func compute(dailyLoad: [DailyLoad], today: Date = Date()) -> PMCResult {
        let cal = Calendar.current
        let endDay = cal.startOfDay(for: today)

        var byDay: [Date: TrainingLoad] = [:]
        for d in dailyLoad {
            byDay[cal.startOfDay(for: d.date), default: .init()] += d.load
        }

        guard let firstActivityDay = byDay.keys.min() else {
            return PMCResult(points: [], forecast: [], snapshot: nil, dailyLoad: dailyLoad)
        }
        let points = run(from: PMCPoint(date: firstActivityDay, endurance: .init()),
                         start: min(firstActivityDay, endDay), through: endDay, load: byDay)
        return PMCResult(points: points, forecast: [], snapshot: points.last, dailyLoad: dailyLoad)
    }

    /// The one EWMA loop: every day from `start` through `end`, on from `seed`'s values.
    private static func run(from seed: PMCPoint, start: Date, through end: Date,
                            load: [Date: TrainingLoad]) -> [PMCPoint] {
        let cal = Calendar.current
        var endurance = seed.endurance, strength = seed.strength
        var points: [PMCPoint] = []
        var day = start
        while day <= end {
            let today = load[day] ?? .init()
            endurance.advance(load: today.tss)
            strength.advance(load: today.strength)
            points.append(PMCPoint(date: day, endurance: endurance, strength: strength))
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return points
    }

    // MARK: - Forward projection

    /// How far ahead the forecast runs by default (6 weeks — beyond that the EWMA
    /// of a static plan is no longer informative and most plans aren't scheduled).
    /// `nonisolated` so it can serve as a default argument value, which is
    /// evaluated outside the main actor.
    nonisolated static let forecastDays = 42

    /// Continue the PMC forward from the last historic point using the planned
    /// (not-yet-completed) load per future day. Pure. Returns one point per day
    /// from today+1 through the last planned day (capped at `maxHorizonDays`);
    /// empty when nothing is planned ahead. Today itself stays in the historic
    /// series (it already carries actual load), so projection starts at today+1 to
    /// avoid double-counting a session that is both planned and partly done.
    static func project(
        history points: [PMCPoint],
        plannedByDay: [Date: TrainingLoad],
        today: Date = Date(),
        maxHorizonDays: Int = forecastDays
    ) -> [PMCPoint] {
        guard let last = points.last else { return [] }
        let cal = Calendar.current
        let startDay = cal.startOfDay(for: today)
        let futurePlanned = plannedByDay.filter { $0.key > startDay && $0.value.total > 0 }
        guard let lastPlanned = futurePlanned.keys.max() else { return [] }
        let horizonCap = cal.date(byAdding: .day, value: maxHorizonDays, to: startDay) ?? lastPlanned
        let endDay = min(lastPlanned, horizonCap)

        guard let first = cal.date(byAdding: .day, value: 1, to: startDay) else { return [] }
        return run(from: last, start: first, through: endDay, load: plannedByDay)
    }

    /// Total planned load per future day, derived from scheduled workouts.
    @MainActor
    static func plannedLoadByDay(_ scheduled: [WorkoutRecord]) -> [Date: TrainingLoad] {
        let cal = Calendar.current
        var byDay: [Date: TrainingLoad] = [:]
        for w in scheduled {
            byDay[cal.startOfDay(for: w.date), default: .init()] += w.plannedLoad
        }
        return byDay
    }

    /// Convenience: read the local store and compute the current PMC, including
    /// the forward projection from upcoming planned workouts. Pass
    /// `forecastDays: 0` to skip the (slightly more expensive) projection.
    @MainActor
    static func current(
        store: TrainingDataStore? = nil,
        today: Date = Date(),
        historyDays: Int = 365,
        forecastDays: Int = forecastDays
    ) -> PMCResult {
        let perf = Perf.begin("PMCEngine.current"); defer { Perf.end(perf) }
        let store = store ?? .shared
        let cal = Calendar.current
        let from = cal.date(byAdding: .day, value: -historyDays, to: today) ?? today
        let daily = store.dailyLoad(from: from, to: today)
        let result = compute(dailyLoad: daily, today: today)

        guard forecastDays > 0 else { return result }
        let startDay = cal.startOfDay(for: today)
        let to = cal.date(byAdding: .day, value: forecastDays, to: startDay) ?? startDay
        let scheduled = store.asExpected(store.scheduledWorkouts(from: startDay, to: to))
        let forecast = project(
            history: result.points,
            plannedByDay: plannedLoadByDay(scheduled),
            today: today,
            maxHorizonDays: forecastDays
        )
        return PMCResult(points: result.points, forecast: forecast, snapshot: result.snapshot, dailyLoad: daily)
    }

    // MARK: - Seeded simulation (ATP)

    /// EWMA forward from an explicit anchor (date + seed CTL/ATL) over a daily TSS
    /// map, one point per day through `end` (inclusive) — endurance alone. Same EWMA
    /// core as `compute`/`project`, just seeded explicitly instead of from history — the ATP
    /// draws its plan-CTL curve from `(startDate, startingCTL)` over the planned TSS.
    static func simulate(
        anchorDate: Date,
        ctl0: Double,
        atl0: Double = 0,
        dailyTSS: [Date: Double],
        through end: Date
    ) -> [PMCPoint] {
        let cal = Calendar.current
        let day = cal.startOfDay(for: anchorDate)
        let endDay = cal.startOfDay(for: end)
        guard day <= endDay else { return [] }
        let anchor = PMCPoint(date: day, ctl: ctl0, atl: atl0, tsb: ctl0 - atl0)
        guard let next = cal.date(byAdding: .day, value: 1, to: day) else { return [anchor] }
        return [anchor] + run(from: anchor, start: next, through: endDay,
                              load: dailyTSS.mapValues { TrainingLoad(tss: $0) })
    }

    /// Pure detraining decay from an anchor with zero TSS ("if the athlete stops
    /// training") — `simulate` with an empty plan.
    static func decay(fromDate: Date, ctl0: Double, atl0: Double = 0, through end: Date) -> [PMCPoint] {
        simulate(anchorDate: fromDate, ctl0: ctl0, atl0: atl0, dailyTSS: [:], through: end)
    }
}
