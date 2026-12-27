import Foundation

// MARK: - ATP engine (pure)
//
// Turns the period shells + methodology params + sparse overrides into the weekly
// plan, then derives the daily CTL curves via PMCEngine. Both methodologies share ONE
// progressive `loadShape` (base→build climbs `loadProgression` per week, recovery/taper
// dip, pins fixed); they differ only in how its level is set:
//   • weeklyTSS  — scaled so the season mean ≈ weeklyAverageTSS.
//   • targetCTL  — level solved (closed form; CTL is linear in it) so the forward-
//     simulated CTL reaches each event target, as far as the max ramp rate allows.
// Every load here is in points, whatever its name says: TSS plus, once strength has a share
// of the plan (`strengthShare`), strength points. The solvers know only their sum; the
// daily curve keeps the two parts apart, because race day is told from endurance alone. A
// plan without strength reads Fitness without its strength part.
// CTL is daily (never on the weekly row); the table samples the curve at week-end.

/// The races of an A event's week with their expected load (`RaceLoad`).
struct ATPRaceWeek: Sendable {
    /// Days from Monday, 0…6 → that day's race legs.
    let legsByDay: [Int: [RaceLegLoad]]

    var legs: [RaceLegLoad] { legsByDay.values.flatMap { $0 } }
    var tss: Double { legs.reduce(0) { $0 + $1.tss } }
    /// The days left for training: before the week's last race, without one of their own.
    var trainingDays: [Int] { (0..<(legsByDay.keys.max() ?? 0)).filter { legsByDay[$0] == nil } }

    /// `total` over the week's days: the races on theirs, the rest before them.
    func daily(_ total: Double) -> [Double] {
        let raceTSS = min(total, tss)
        let days = trainingDays.isEmpty ? (0..<7).filter { legsByDay[$0] == nil } : trainingDays
        return (0..<7).map { day in
            if let legs = legsByDay[day] { return tss > 0 ? legs.reduce(0) { $0 + $1.tss } * raceTSS / tss : 0 }
            return days.contains(day) ? (total - raceTSS) / Double(days.count) : 0
        }
    }
}

/// One week of the finished plan. No CTL fields — those live in `ATPPlan`'s curves.
struct ATPWeekPlan: ATPWeek, Sendable, Identifiable {
    let weekStart: Date
    var id: Date { weekStart }
    let period: ATPPeriod
    let periodWeekIndex: Int
    let isRecovery: Bool
    let isTaper: Bool
    /// Below the usual load without being a recovery week: taper, peak, race or transition.
    var isEased: Bool { isTaper || !period.isBaseOrBuild }
    let plannedTSS: Double
    let rampRate: Double          // ΔCTL vs the previous week (from the plan curve)
    let rampExceeded: Bool        // ramp climbs faster than params.maxRampRate (TP's unsustainable-ramp flag)
    let pinned: Bool
    let weeksToNextEvent: Int?
    let nextEventID: String?
    var race: ATPRaceWeek? = nil

    /// Pinned to 0: an illness or a holiday, with no goal to reach.
    var isBreak: Bool { pinned && plannedTSS == 0 }
}

/// The full derived ATP the UI renders: the weekly grid plus the three daily CTL
/// curves (all from `PMCEngine` with different input) and the events for markers.
struct ATPPlan: Sendable {
    let weeks: [ATPWeekPlan]
    let planCurve: [PMCPoint]         // follow the ATP, anchored at (startDate, startingCTL)
    let detrainingCurve: [PMCPoint]   // if the athlete stops training (decay from today)
    let actualCurve: [PMCPoint]       // from completed activities
    /// Completed load bucketed by week (Monday) — the "done" bars over the plan.
    let completedTSSByWeek: [Date: Double]
    let events: [ATPEventInput]
    /// The athlete's max CTL ramp per week — also the band either side of the plan
    /// within which actual fitness counts as on plan.
    let maxRampRate: Double
    /// Strength's part of the planned load; nil when the plan doesn't count strength.
    let strengthShare: Double?
    /// The weeks a new season starts in, the first season's aside.
    var newSeasons: [Date] = []
    /// The events whose target CTL the max ramp rate keeps out of reach, with the CTL the
    /// plan gets to.
    var missedTargets: [(event: ATPEventInput, ctl: Double)] = []

    var countsStrength: Bool { strengthShare != nil }
    /// What the planned load is called: only a sum that can hold strength is in points.
    var loadUnit: String { countsStrength ? "points" : "TSS" }

    /// The plan at the start of `event`'s day, before the race itself counts; nil when the
    /// plan starts later.
    func raceMorning(_ event: ATPEventInput) -> PMCPoint? {
        let day = Calendar.current.startOfDay(for: event.date)
        return planCurve.last { $0.date < day }
    }

    /// The plan curve's fitness on `date`'s day; nil before the plan starts.
    func plannedCTL(on date: Date) -> Double? {
        planCurve.last { $0.date <= date }?.ctl
    }

    /// Actual minus planned fitness on `date`'s day; nil unless both curves reach it.
    func fitnessGap(on date: Date) -> Double? {
        guard let actual = actualCurve.last(where: { $0.date <= date })?.ctl,
              let planned = plannedCTL(on: date) else { return nil }
        return actual - planned
    }

    /// Weeks ramping faster than the max that haven't ended by `today` — a past
    /// week's ramp can't be acted on any more.
    func rampWarnings(asOf today: Date) -> [ATPWeekPlan] {
        let cal = Calendar.current
        return weeks.filter { $0.rampExceeded && cal.date(byAdding: .day, value: 7, to: $0.weekStart)! > today }
    }
}

enum ATPEngine {

    // MARK: Shared shape + weekly EWMA

    /// 7-day decay — the closed form of `PMCEngine`'s daily CTL EWMA, so the
    /// back-solver shares the single time constant rather than re-deriving it.
    private static var weeklyDecay: Double {
        let alpha = 1 - exp(-1 / PMCEngine.ctlTimeConstant)
        return pow(1 - alpha, 7)
    }

    /// Per-week relative load weight (coefficient on the plan level). Base/build load
    /// rises `loadProgression^k` across a segment (k = active load week, reset per
    /// segment, held across recovery weeks); recovery/taper dip relative to that block
    /// level; peak/race/transition are the light `periodLoad` periods.
    private static func loadShape(_ shells: [ATPWeekShell]) -> [Double] {
        var out = [Double](repeating: 0, count: shells.count)
        var k = 0
        var inSegment = false
        for (i, s) in shells.enumerated() {
            guard s.period.isBaseOrBuild else {
                out[i] = ATPConstants.periodLoad[s.period] ?? 0.20
                inSegment = false
                continue
            }
            if !inSegment { k = 0; inSegment = true }
            else if !s.isRecovery { k += 1 }             // recovery holds the level, doesn't advance it
            let level = pow(ATPConstants.loadProgression, Double(k))
            out[i] = s.isRecovery ? level * ATPConstants.recoveryLoadFactor
                   : s.isTaper ? level * ATPConstants.taperLoadFactor
                   : level
        }
        return out
    }

    /// End-of-week CTL per week from weekly TSS (TSS spread evenly across 7 days):
    /// `C_w = C_{w-1}·β + (T_w / 7)(1 − β)`; a race week day by day.
    private static func forwardWeeklyCTL(tss: [Double], races: [ATPRaceWeek?], c0: Double, beta: Double) -> [Double] {
        var c = c0
        return zip(tss, races).map { t, race in
            c = race.map { ctl(after: $0.daily(t)[...], from: c, beta: beta) } ?? c * beta + (t / 7) * (1 - beta)
            return c
        }
    }

    /// CTL after single days of load.
    private static func ctl(after days: ArraySlice<Double>, from c0: Double, beta: Double) -> Double {
        let decay = pow(beta, 1.0 / 7)
        return days.reduce(c0) { $0 * decay + $1 * (1 - decay) }
    }

    /// The A-race weeks whose expected load is known, by week start. A race week without one
    /// (an event with no legs) keeps the flat `periodLoad` share.
    static func raceWeeks(shells: [ATPWeekShell], events: [ATPEventInput], thresholds: PerformanceSnapshot,
                          bikeSpeed: BikeRaceSpeed) -> [Date: ATPRaceWeek] {
        let raceStarts = Set(shells.filter { $0.period == .race }.map(\.weekStart))
        var legs: [Date: [Int: [RaceLegLoad]]] = [:]
        for event in events {
            let start = TrainingVolume.weekStart(of: event.date)
            guard raceStarts.contains(start),
                  let day = Calendar.current.dateComponents([.day], from: start, to: event.date).day else { continue }
            let load = RaceLoad.legs(event.legs, effort: event.effort, thresholds: thresholds, bikeSpeed: bikeSpeed)
            if load.contains(where: { $0.tss > 0 }) { legs[start, default: [:]][day, default: []] += load }
        }
        return legs.mapValues(ATPRaceWeek.init)
    }

    /// The race week's training weight: the light share, for the days before the race only.
    private static func trainingShape(_ shape: Double, race: ATPRaceWeek?) -> Double {
        race.map { shape * Double($0.trainingDays.count) / 7 } ?? shape
    }

    private static func pinMap(_ overrides: [ATPWeekOverrideInput]) -> [Date: Double] {
        Dictionary(overrides.map { (TrainingVolume.weekStart(of: $0.weekStart), $0.pinnedTSS) },
                   uniquingKeysWith: { _, last in last })
    }

    // MARK: Weekly-TSS mode

    /// Distribute the season budget by shape weight; pins are fixed and the free
    /// weeks absorb the slack (pin one week low → the neighbours rise to hold the
    /// average). Clamped to the easiest/hardest bounds.
    /// A race's expected load is fixed like a pin, outside the bounds. `finished` weeks keep
    /// the load they had and don't move the others: a new average is meant for the weeks to
    /// come, not to make up for the ones before.
    static func weeklyTSS(shells: [ATPWeekShell], params: ATPParams, overrides: [ATPWeekOverrideInput],
                          races: [Date: ATPRaceWeek] = [:], finished: [Date: Double] = [:]) -> [ATPWeekPlan] {
        let pins = pinMap(overrides)
        let avg = params.weeklyAverageTSS
        let easiest = avg * ATPConstants.easiestFraction
        let hardest = avg * ATPConstants.hardestFraction
        let n = shells.count
        let shape = zip(loadShape(shells), shells).map { trainingShape($0, race: races[$1.weekStart]) }

        var pinnedSum = 0.0
        var weightSum = 0.0
        for (i, s) in shells.enumerated() {
            if let p = pins[s.weekStart] { pinnedSum += p } else {
                weightSum += shape[i]
                pinnedSum += races[s.weekStart]?.tss ?? 0
            }
        }
        let freeBudget = max(0, avg * Double(n) - pinnedSum)

        var tss = [Double](repeating: 0, count: n)
        for (i, s) in shells.enumerated() {
            if let p = pins[s.weekStart] {
                tss[i] = p
            } else {
                let raceTSS = races[s.weekStart]?.tss ?? 0
                guard weightSum > 0 else { tss[i] = raceTSS.rounded(); continue }
                let raw = freeBudget * shape[i] / weightSum
                // Race/transition are deliberately light — don't lift them to the easiest floor.
                let floor = (s.period == .race || s.period == .transition) ? 0 : easiest
                tss[i] = (raceTSS + min(hardest, max(floor, raw))).rounded()
            }
        }
        for (i, s) in shells.enumerated() { tss[i] = finished[s.weekStart] ?? tss[i] }
        return assemble(shells: shells, tss: tss, pins: pins, races: races, params: params)
    }

    // MARK: Target-CTL mode

    /// Weekly TSS so the projected CTL **reaches** each event's `targetCTL` — every
    /// target a *lower bound*, not an exact hit.
    ///
    /// The season load is the progressive `loadShape` (base→build climbs `loadProgression`
    /// per week, recovery/taper dip) scaled by a plan level `L`; pinned weeks are fixed
    /// (rest **or** camp). Weekly CTL is linear in `L`, so the level an event needs is
    /// closed-form: simulate at `L=0` and `L=1`, read CTL at the event week, interpolate to
    /// the target. CTL is only ever forward-simulated (never inverted), so
    /// peak/taper/transition weeks just decay out — no CTL target needed for a falling week.
    /// The event that needs the highest level sets the weeks up to its own, never a later
    /// one: a close event's steep build carried on would climb with `loadProgression` far past
    /// every target. From there the rest are solved again. A lower event before a higher one
    /// needs less, so it never forces detraining — you train through.
    /// The level stops where a week would ramp faster than `maxRampRate`: the target is then
    /// missed and said to be (`ATPPlan.missedTargets`), not chased with a load nobody can do.
    /// `finished` weeks are fixed at the load they had, so a change applies from the running
    /// week on.
    /// In a race week the target is the fitness on race morning: the race's own load, fixed
    /// like a pin, doesn't count towards it.
    static func targetCTL(shells: [ATPWeekShell], params: ATPParams, events: [ATPEventInput], overrides: [ATPWeekOverrideInput],
                          races: [Date: ATPRaceWeek] = [:], finished: [Date: Double] = [:]) -> [ATPWeekPlan] {
        let pins = pinMap(overrides)
        let beta = weeklyDecay
        let n = shells.count
        let c0 = params.startingCTL ?? 0
        let shape = loadShape(shells)

        // Split each week into level-scaled (α·L) and fixed (β, = a pin) parts. A pinned
        // week is constant; everything else scales with the plan level.
        var alpha = shape, konst = [Double](repeating: 0, count: n)
        for (i, s) in shells.enumerated() {
            if let pin = pins[s.weekStart] {
                alpha[i] = 0; konst[i] = pin
            } else if let race = races[s.weekStart] {
                alpha[i] = trainingShape(shape[i], race: race); konst[i] = race.tss
            }
        }
        let raceWeeks = shells.map { races[$0.weekStart] }
        // The ramp limit reads the season as laid out: with the finished weeks fixed it would
        // loosen from week to week.
        let laidOut = (alpha: alpha, konst: konst)
        for (i, s) in shells.enumerated() {
            if let load = finished[s.weekStart] { alpha[i] = 0; konst[i] = load }
        }

        /// The highest level at which no free week from `from` to `last` ramps faster than allowed.
        func rampLimit(from: Int, last: Int, c: Double) -> Double {
            guard params.maxRampRate > 0 else { return .infinity }
            func ramps(level: Double) -> [Double] {
                let load = (from...last).map { laidOut.konst[$0] + laidOut.alpha[$0] * level }
                let ctl = forwardWeeklyCTL(tss: load, races: Array(raceWeeks[from...last]), c0: c, beta: beta)
                return zip(ctl, [c] + ctl).map { $0 - $1 }
            }
            let base = ramps(level: 0), one = ramps(level: 1)
            return zip(from...last, zip(base, one)).reduce(Double.infinity) { limit, week in
                let (i, (base, one)) = week
                guard laidOut.alpha[i] > 0, raceWeeks[i] == nil, one > base else { return limit }
                return min(limit, max(0, (params.maxRampRate - base) / (one - base)))
            }
        }

        typealias Anchor = (aw: Int, day: Int, target: Double)

        /// CTL at the end of `anchor`'s week for a given plan level (β + α·L spread over the
        /// days), or in a race week on the morning of its day, from CTL `c` before week `from`.
        func ctlAt(_ anchor: Anchor, level: Double, from: Int, c: Double) -> Double {
            let load = (from...anchor.aw).map { konst[$0] + alpha[$0] * level }
            guard let race = raceWeeks[anchor.aw] else {
                return forwardWeeklyCTL(tss: load, races: Array(raceWeeks[from...anchor.aw]), c0: c, beta: beta).last ?? c
            }
            let before = forwardWeeklyCTL(tss: load.dropLast(), races: Array(raceWeeks[from..<anchor.aw]), c0: c, beta: beta).last ?? c
            return ctl(after: race.daily(load[load.count - 1])[..<anchor.day], from: before, beta: beta)
        }

        /// The level that takes CTL from `c` before week `from` to `anchor`'s target. Fitness
        /// above the target counts as the target: the weeks then hold it instead of stopping
        /// until it has decayed.
        func level(for anchor: Anchor, from: Int, c: Double) -> Double {
            let c = min(c, anchor.target)
            let base = ctlAt(anchor, level: 0, from: from, c: c)          // fixed weeks (pins) and races only
            let span = ctlAt(anchor, level: 1, from: from, c: c) - base   // marginal CTL per unit level (linear)
            return span > 1e-9 ? max(0, (anchor.target - base) / span) : 0
        }

        var open: [Anchor] = events.compactMap { ev in
            guard let t = ev.targetCTL,
                  let wi = shells.firstIndex(where: { $0.weekStart == TrainingVolume.weekStart(of: ev.date) })
            else { return nil }
            return (wi, Calendar.current.dateComponents([.day], from: shells[wi].weekStart, to: ev.date).day ?? 0, t)
        }

        // No target set: hold current fitness flat (c0·7 = steady-state TSS).
        var tss = (0..<n).map { i in
            if let race = raceWeeks[i], pins[shells[i].weekStart] == nil {
                return race.tss + c0 * 7 * alpha[i]
            }
            return alpha[i] == 0 ? konst[i] : c0 * 7
        }
        var from = 0, c = c0
        while let (binding, needed) = open.map({ ($0, level(for: $0, from: from, c: c)) }).max(by: { $0.1 < $1.1 }) {
            let level = min(needed, rampLimit(from: from, last: binding.aw, c: c))
            // The weeks after the last event keep its level.
            for i in from..<n { tss[i] = konst[i] + alpha[i] * level }
            c = forwardWeeklyCTL(tss: Array(tss[from...binding.aw]), races: Array(raceWeeks[from...binding.aw]), c0: c, beta: beta).last ?? c
            from = binding.aw + 1
            open.removeAll { $0.aw < from }
        }

        // Pins are hard overrides; everything else rounds.
        for i in 0..<n { tss[i] = (finished[shells[i].weekStart] ?? pins[shells[i].weekStart] ?? tss[i]).rounded() }
        return assemble(shells: shells, tss: tss, pins: pins, races: races, params: params)
    }

    // MARK: Assembly + daily spread

    private static func assemble(shells: [ATPWeekShell], tss: [Double], pins: [Date: Double],
                                 races: [Date: ATPRaceWeek], params: ATPParams) -> [ATPWeekPlan] {
        let ctl = forwardWeeklyCTL(tss: tss, races: shells.map { races[$0.weekStart] }, c0: params.startingCTL ?? 0, beta: weeklyDecay)
        var prev = params.startingCTL ?? 0
        var out: [ATPWeekPlan] = []
        for (i, s) in shells.enumerated() {
            let ramp = ctl[i] - prev
            prev = ctl[i]
            out.append(ATPWeekPlan(
                weekStart: s.weekStart, period: s.period, periodWeekIndex: s.periodWeekIndex,
                isRecovery: s.isRecovery, isTaper: s.isTaper, plannedTSS: tss[i], rampRate: ramp,
                // The jump of a race week is the race itself, not training to hold back on. A
                // load in whole points can lie a hair over the limit it was solved for.
                rampExceeded: params.maxRampRate > 0 && ramp > params.maxRampRate + 0.05 && races[s.weekStart] == nil,
                pinned: pins[s.weekStart] != nil,
                weeksToNextEvent: s.weeksToNextEvent, nextEventID: s.nextEventID,
                race: races[s.weekStart]))
        }
        return out
    }

    /// Spread each week's planned load evenly across its 7 days, a race week's by its race
    /// days — the input to the plan-CTL curve. A race is endurance; of everything else
    /// strength takes its share. Reconciled with reality the way `WeeklyTargets` does: where a
    /// week already has real scheduled/completed TSS beyond the ATP budget, the
    /// larger total wins (`max`), so the near-term forecast and the far-term plan
    /// agree instead of double-counting.
    static func dailyPlannedLoad(weeks: [ATPWeekPlan], scheduled: [Date: Double] = [:],
                                 strengthShare: Double = 0) -> [Date: TrainingLoad] {
        let cal = Calendar.current
        var out: [Date: TrainingLoad] = [:]
        for w in weeks {
            let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: w.weekStart) }
            let weekSched = days.reduce(0.0) { $0 + (scheduled[cal.startOfDay(for: $1)] ?? 0) }
            let total = max(w.plannedTSS, weekSched)
            let loads = w.race?.daily(total) ?? [Double](repeating: total / 7, count: 7)
            for (offset, (d, load)) in zip(days, loads).enumerated() {
                let strength = w.race?.legsByDay[offset] == nil ? load * strengthShare : 0
                out[cal.startOfDay(for: d)] = TrainingLoad(tss: load - strength, strengthPoints: strength)
            }
        }
        return out
    }

    // MARK: Build

    /// Compose the full plan, season by season: layout → solve (by methodology) → daily CTL
    /// curves. Pure. Returns nil when there's nothing to periodize toward (no A/B event).
    /// `history` holds both parts of Fitness; without a `strengthShare` the plan starts from
    /// and is compared with the endurance part.
    static func build(
        seasons: [ATPParams],
        events: [ATPEventInput],
        overrides: [ATPWeekOverrideInput],
        finished: [FinishedWeek] = [],
        thresholds: PerformanceSnapshot = PerformanceSnapshot(),
        bikeSpeed: BikeRaceSpeed = .typical,
        history: [PMCPoint],
        scheduled: [Date: Double] = [:],
        completedTSSByWeek: [Date: Double] = [:],
        strengthShare: Double? = nil,
        today: Date = Date()
    ) -> ATPPlan? {
        let perf = Perf.begin("ATPEngine.build"); defer { Perf.end(perf) }
        let laidOut = ATPPeriodization.seasons(seasons, events: events, finished: finished)
        let share = strengthShare ?? 0
        let history = strengthShare == nil ? history.map(\.enduranceOnly) : history
        let done = Dictionary(finished.compactMap { week in week.plan.map { (week.weekStart, $0.load) } }, uniquingKeysWith: { first, _ in first })
        let cal = Calendar.current
        let todayDay = cal.startOfDay(for: today)

        var weeks: [ATPWeekPlan] = [], planCurve: [PMCPoint] = []
        var missed: [(event: ATPEventInput, ctl: Double)] = []
        for season in laidOut where !season.shells.isEmpty {
            let anchor = anchor(of: season.params, history: history, plan: planCurve, share: share, today: todayDay)
            let races = raceWeeks(shells: season.shells, events: season.events, thresholds: thresholds, bikeSpeed: bikeSpeed)
            // The weeks are solved from the endurance fitness and what the share adds to it, however
            // much strength the athlete has done: a share they have yet to grow into must not raise
            // their endurance weeks to make up for it.
            var params = season.params
            params.startingCTL = params.startingCTL ?? (share < 1 ? anchor.endurance.ctl / (1 - share) : anchor.ctl)
            let solve = params.methodology == .weeklyTSS
                ? weeklyTSS(shells: season.shells, params: params, overrides: overrides, races: races, finished: done)
                : targetCTL(shells: season.shells, params: params, events: season.events, overrides: overrides, races: races, finished: done)
            let own = solve.filter { season.contains($0.weekStart) }
            guard let last = own.last?.weekStart else { continue }
            // The last curve runs a few weeks past the last event so the post-event detraining /
            // "Not-Set" decay is visible (the plan bars stop at the event).
            let lastEvent = season.events.filter { $0.priority != .c }.map { TrainingVolume.weekStart(of: $0.date) }.max() ?? last
            let tail = cal.date(byAdding: .weekOfYear, value: ATPConstants.chartTailWeeks, to: lastEvent) ?? last
            guard let through = cal.date(byAdding: .day, value: season.end == nil ? 6 : -1, to: season.end ?? max(tail, last)) else { continue }
            let curve = PMCEngine.simulate(
                from: anchor, dailyLoad: dailyPlannedLoad(weeks: own, scheduled: scheduled, strengthShare: share), through: through)
            planCurve += curve
            weeks += own
            guard params.methodology == .targetCTL else { continue }
            missed += season.events.compactMap { event in
                let week = TrainingVolume.weekStart(of: event.date)
                guard let target = event.targetCTL, event.date >= todayDay, season.contains(week) else { return nil }
                // Where the solver reads it: a race week's on race morning, else at the week's end.
                let end = races[week] == nil ? cal.date(byAdding: .day, value: 7, to: week) ?? event.date : cal.startOfDay(for: event.date)
                guard let ctl = curve.last(where: { $0.date < end })?.ctl, ctl < target - 1 else { return nil }
                return (event, ctl)
            }
        }
        guard let horizon = planCurve.last?.date, let first = weeks.first?.weekStart else { return nil }

        let now = history.last(where: { $0.date <= todayDay }) ?? history.last
        let detraining = PMCEngine.simulate(
            from: PMCPoint(date: todayDay, endurance: PMCValues(ctl: now?.endurance.ctl ?? 0),
                           strength: PMCValues(ctl: now?.strength.ctl ?? 0)),
            dailyLoad: [:], through: horizon)

        let current = laidOut.last { TrainingVolume.weekStart(of: $0.params.startDate) <= todayDay } ?? laidOut.first
        return ATPPlan(weeks: weeks, planCurve: planCurve, detrainingCurve: detraining,
                       actualCurve: history, completedTSSByWeek: completedTSSByWeek, events: events,
                       maxRampRate: current?.params.maxRampRate ?? 0, strengthShare: strengthShare,
                       newSeasons: laidOut.map { TrainingVolume.weekStart(of: $0.params.startDate) }.filter { $0 > first },
                       missedTargets: missed)
    }

    /// Where a season's curve starts: the explicit seed CTL, split by the share, else the
    /// actual fitness on the day, or for a season to come what the `plan` before it reaches.
    /// Fatigue is the one there too (else steady-state = CTL), so the plan's Form
    /// (TSB = CTL − ATL) starts realistic instead of at +startingCTL.
    private static func anchor(of params: ATPParams, history: [PMCPoint], plan: [PMCPoint], share: Double, today: Date) -> PMCPoint {
        let day = TrainingVolume.weekStart(of: params.startDate)
        let atAnchor = (day > today ? plan.last { $0.date <= day } : nil) ?? history.last { $0.date <= day }
        func seed(_ part: KeyPath<PMCPoint, PMCValues>, share: Double) -> PMCValues {
            let ctl = params.startingCTL.map { $0 * share } ?? (atAnchor ?? history.first)?[keyPath: part].ctl ?? 0
            return PMCValues(ctl: ctl, atl: atAnchor?[keyPath: part].atl ?? ctl)
        }
        return PMCPoint(date: day, endurance: seed(\.endurance, share: 1 - share), strength: seed(\.strength, share: share))
    }

    /// Read the store + the actual PMC and build the current plan. Mirrors
    /// `PMCEngine.current` / `WeeklyTargets.targets`. Nil when no ATP exists yet.
    /// `pmc` is the caller's own `PMCEngine.current` result, when it has one.
    @MainActor
    static func current(store: TrainingDataStore? = nil, today: Date = Date(), pmc: PMCResult? = nil) -> ATPPlan? {
        let store = store ?? .shared
        let seasons = store.atpSeasons()
        guard !seasons.isEmpty else { return nil }
        let pmc = pmc ?? PMCEngine.current(store: store, today: today, forecastDays: 0)
        let strengthShare = store.coachWeeklyStructure().strengthShare
        // Completed load per week, for the "done" bars over the plan.
        var completed: [Date: Double] = [:]
        for d in pmc.dailyLoad {
            completed[TrainingVolume.weekStart(of: d.date), default: 0] += strengthShare == nil ? d.load.tss : d.load.total
        }
        let events = store.atpEvents()
        return build(seasons: seasons, events: events, overrides: store.atpOverrides(), finished: store.finishedWeeks(),
                     thresholds: store.latestSnapshot(), bikeSpeed: store.bikeRaceSpeed(for: events.flatMap(\.legs)),
                     history: pmc.points, completedTSSByWeek: completed,
                     strengthShare: strengthShare, today: today)
    }

    // MARK: Helpers

    /// TP "Estimate Starting Fitness": weekly training hours × sport factor (Appendix
    /// A) → seed CTL. `sport` is one of "cyclist" / "triathlete" / "runner".
    static func estimateStartingCTL(weeklyHours: Double, sport: String) -> Double {
        let perHour = ATPConstants.startingCTLPerHour[sport.lowercased()]
            ?? ATPConstants.startingCTLPerHour["triathlete"]!
        return (weeklyHours * perHour).rounded()
    }
}

extension PMCResult {
    /// The part of Fitness `plan` counts, which everything set beside its curve or its ramp
    /// limit has to be: endurance for a plan without strength. All of it without a plan.
    func counted(by plan: ATPPlan?) -> PMCResult {
        guard let plan, !plan.countsStrength else { return self }
        return PMCResult(points: points.map(\.enduranceOnly), forecast: forecast.map(\.enduranceOnly),
                         snapshot: snapshot?.enduranceOnly, dailyLoad: dailyLoad)
    }

    /// Fitness has a strength part that `plan` doesn't count, so a curve beside the plan is
    /// named "endurance".
    func hidesStrength(from plan: ATPPlan?) -> Bool {
        plan.map { !$0.countsStrength } == true && snapshot?.showsStrength == true
    }
}
