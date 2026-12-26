import Foundation

// MARK: - ATP engine (pure)
//
// Turns the period shells + methodology params + sparse overrides into the weekly
// plan, then derives the daily CTL curves via PMCEngine. Both methodologies share ONE
// progressive `loadShape` (base→build climbs `loadProgression` per week, recovery/taper
// dip, pins fixed); they differ only in how its level is set:
//   • weeklyTSS  — scaled so the season mean ≈ weeklyAverageTSS.
//   • targetCTL  — level solved (closed form; CTL is linear in it) so the forward-
//     simulated CTL reaches each event target. Ramp is reported, not enforced.
// Endurance only: every CTL here is Fitness without its strength part, so squats never
// improve a marathon forecast.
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
    let plannedTSS: Double
    let rampRate: Double          // ΔCTL vs the previous week (from the plan curve)
    let rampExceeded: Bool        // ramp climbs faster than params.maxRampRate (TP's unsustainable-ramp flag)
    let pinned: Bool
    let weeksToNextEvent: Int?
    let nextEventID: String?
    var race: ATPRaceWeek? = nil
}

/// The full derived ATP the UI renders: the weekly grid plus the three daily CTL
/// curves (all from `PMCEngine` with different input) and the events for markers.
struct ATPPlan: Sendable {
    let weeks: [ATPWeekPlan]
    let planCurve: [PMCPoint]         // follow the ATP, anchored at (startDate, startingCTL)
    let detrainingCurve: [PMCPoint]   // if the athlete stops training (decay from today)
    let actualCurve: [PMCPoint]       // from completed activities
    /// Completed TSS bucketed by week (Monday) — the "done" bars over the plan.
    let completedTSSByWeek: [Date: Double]
    let events: [ATPEventInput]
    /// The athlete's max CTL ramp per week — also the band either side of the plan
    /// within which actual fitness counts as on plan.
    let maxRampRate: Double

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
    /// A race's expected load is fixed like a pin, outside the bounds.
    static func weeklyTSS(shells: [ATPWeekShell], params: ATPParams, overrides: [ATPWeekOverrideInput],
                          races: [Date: ATPRaceWeek] = [:]) -> [ATPWeekPlan] {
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
        return assemble(shells: shells, tss: tss, pins: pins, races: races, params: params)
    }

    // MARK: Target-CTL mode

    /// Weekly TSS so the projected CTL **reaches** each event's `targetCTL` — every
    /// target a *lower bound*, not an exact hit.
    ///
    /// The season load is the progressive `loadShape` (base→build climbs `loadProgression`
    /// per week, recovery/taper dip) scaled by a single plan level `L`; pinned weeks are
    /// fixed (rest **or** camp). Weekly CTL is linear in `L`, so `L` is closed-form:
    /// simulate at `L=0` and `L=1`, read CTL at the event week, interpolate to the target.
    /// CTL is only ever forward-simulated (never inverted), so peak/taper/transition weeks
    /// just decay out — no CTL target needed for a falling week. Each event solves its own
    /// plan; the pointwise max keeps the invariant that adding an event only ever *raises*
    /// load (a lower event before a higher one never forces detraining — you train through).
    /// The ramp is a reported consequence; a week over `maxRampRate` is flagged in assemble.
    /// In a race week the target is the fitness on race morning: the race's own load, fixed
    /// like a pin, doesn't count towards it.
    static func targetCTL(shells: [ATPWeekShell], params: ATPParams, events: [ATPEventInput], overrides: [ATPWeekOverrideInput],
                          races: [Date: ATPRaceWeek] = [:]) -> [ATPWeekPlan] {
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

        /// CTL at the end of week `aw` for a given plan level (β + α·L spread over the days),
        /// or in a race week on the morning of its day `day`.
        func ctlAt(_ aw: Int, day: Int, level: Double) -> Double {
            let load = (0...aw).map { konst[$0] + alpha[$0] * level }
            guard let race = raceWeeks[aw] else {
                return forwardWeeklyCTL(tss: load, races: Array(raceWeeks[0...aw]), c0: c0, beta: beta)[aw]
            }
            let before = forwardWeeklyCTL(tss: Array(load[..<aw]), races: Array(raceWeeks[..<aw]), c0: c0, beta: beta).last ?? c0
            return ctl(after: race.daily(load[aw])[..<day], from: before, beta: beta)
        }

        /// One event's weekly TSS: solve the level so CTL hits `target` at its week.
        func eventTSS(anchorWeek aw: Int, day: Int, target: Double) -> [Double] {
            let base = ctlAt(aw, day: day, level: 0)          // fixed weeks (pins) and races only
            let span = ctlAt(aw, day: day, level: 1) - base             // marginal CTL per unit level (linear)
            let level = span > 1e-9 ? max(0, (target - base) / span) : 0
            return (0..<n).map { konst[$0] + alpha[$0] * level }
        }

        let anchors: [(aw: Int, day: Int, target: Double)] = events.compactMap { ev in
            guard let t = ev.targetCTL,
                  let wi = shells.firstIndex(where: { $0.weekStart == TrainingVolume.weekStart(of: ev.date) })
            else { return nil }
            return (wi, Calendar.current.dateComponents([.day], from: shells[wi].weekStart, to: ev.date).day ?? 0, t)
        }

        // No target set: hold current fitness flat (c0·7 = steady-state TSS). Else pointwise max.
        var tss = anchors.isEmpty ? (0..<n).map { i in
            if let race = raceWeeks[i], pins[shells[i].weekStart] == nil {
                return race.tss + c0 * 7 * alpha[i]
            }
            return alpha[i] == 0 ? konst[i] : c0 * 7
        } : [Double](repeating: 0, count: n)
        for (aw, day, target) in anchors {
            let e = eventTSS(anchorWeek: aw, day: day, target: target)
            for i in 0..<n where e[i] > tss[i] { tss[i] = e[i] }     // pointwise max → targets only raise load
        }

        // Pins are hard overrides; everything else rounds.
        for i in 0..<n { tss[i] = (pins[shells[i].weekStart] ?? tss[i]).rounded() }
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
                // The jump of a race week is the race itself, not training to hold back on.
                rampExceeded: params.maxRampRate > 0 && ramp > params.maxRampRate && races[s.weekStart] == nil,
                pinned: pins[s.weekStart] != nil,
                weeksToNextEvent: s.weeksToNextEvent, nextEventID: s.nextEventID,
                race: races[s.weekStart]))
        }
        return out
    }

    /// Spread each week's planned TSS evenly across its 7 days, a race week's by its race
    /// days — the input to the plan-CTL curve. Reconciled with reality the way `WeeklyTargets` does: where a
    /// week already has real scheduled/completed TSS beyond the ATP budget, the
    /// larger total wins (`max`), so the near-term forecast and the far-term plan
    /// agree instead of double-counting.
    static func dailyPlannedTSS(weeks: [ATPWeekPlan], scheduled: [Date: Double] = [:]) -> [Date: Double] {
        let cal = Calendar.current
        var out: [Date: Double] = [:]
        for w in weeks {
            let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: w.weekStart) }
            let weekSched = days.reduce(0.0) { $0 + (scheduled[cal.startOfDay(for: $1)] ?? 0) }
            let total = max(w.plannedTSS, weekSched)
            let loads = w.race?.daily(total) ?? [Double](repeating: total / 7, count: 7)
            for (d, load) in zip(days, loads) { out[cal.startOfDay(for: d)] = load }
        }
        return out
    }

    // MARK: Build

    /// Compose the full plan: layout → solve (by methodology) → daily CTL curves.
    /// Pure. Returns nil when there's nothing to periodize toward (no A/B event).
    static func build(
        params: ATPParams,
        events: [ATPEventInput],
        overrides: [ATPWeekOverrideInput],
        thresholds: PerformanceSnapshot = PerformanceSnapshot(),
        bikeSpeed: BikeRaceSpeed = .typical,
        history: [PMCPoint],
        scheduled: [Date: Double] = [:],
        completedTSSByWeek: [Date: Double] = [:],
        today: Date = Date()
    ) -> ATPPlan? {
        let perf = Perf.begin("ATPEngine.build"); defer { Perf.end(perf) }
        let shells = ATPPeriodization.layout(params: params, events: events, today: today)
        guard !shells.isEmpty else { return nil }

        // Resolve the seed CTL: explicit, else the actual CTL on the anchor day.
        let resolved: ATPParams
        if params.startingCTL == nil {
            let anchorDay = TrainingVolume.weekStart(of: params.startDate)
            let seed = history.last(where: { $0.date <= anchorDay })?.ctl ?? history.first?.ctl ?? 0
            resolved = ATPParams(startDate: params.startDate, startingCTL: seed, methodology: params.methodology,
                                 recoveryCycle: params.recoveryCycle, maxRampRate: params.maxRampRate,
                                 weeklyAverageTSS: params.weeklyAverageTSS)
        } else {
            resolved = params
        }

        let races = raceWeeks(shells: shells, events: events, thresholds: thresholds, bikeSpeed: bikeSpeed)
        let weeks: [ATPWeekPlan]
        switch resolved.methodology {
        case .weeklyTSS: weeks = weeklyTSS(shells: shells, params: resolved, overrides: overrides, races: races)
        case .targetCTL: weeks = targetCTL(shells: shells, params: resolved, events: events, overrides: overrides, races: races)
        }

        let cal = Calendar.current
        guard let lastWeek = weeks.last?.weekStart else { return nil }
        // Curves run a few weeks past the last event so the post-event detraining /
        // "Not-Set" decay is visible (the plan bars stop at the event).
        let lastEventWeek = events.filter { $0.priority != .c }
            .map { TrainingVolume.weekStart(of: $0.date) }.max() ?? lastWeek
        let tailEnd = cal.date(byAdding: .weekOfYear, value: ATPConstants.chartTailWeeks, to: lastEventWeek) ?? lastWeek
        guard let horizon = cal.date(byAdding: .day, value: 6, to: max(tailEnd, lastWeek)) else { return nil }

        let anchorDay = TrainingVolume.weekStart(of: resolved.startDate)
        // Seed ATL from the actual fatigue at the anchor (else steady-state = CTL), so the
        // plan's Form (TSB = CTL − ATL) starts realistic instead of at +startingCTL.
        let seedATL = history.last(where: { $0.date <= anchorDay })?.atl ?? resolved.startingCTL ?? 0
        let planCurve = PMCEngine.simulate(
            anchorDate: anchorDay, ctl0: resolved.startingCTL ?? 0, atl0: seedATL,
            dailyTSS: dailyPlannedTSS(weeks: weeks, scheduled: scheduled), through: horizon)

        let todayDay = cal.startOfDay(for: today)
        let ctlNow = history.last(where: { $0.date <= todayDay })?.ctl ?? history.last?.ctl ?? 0
        let detraining = PMCEngine.decay(fromDate: todayDay, ctl0: ctlNow, through: horizon)

        return ATPPlan(weeks: weeks, planCurve: planCurve, detrainingCurve: detraining,
                       actualCurve: history, completedTSSByWeek: completedTSSByWeek, events: events,
                       maxRampRate: params.maxRampRate)
    }

    /// Read the store + the actual PMC and build the current plan. Mirrors
    /// `PMCEngine.current` / `WeeklyTargets.targets`. Nil when no ATP exists yet.
    /// `pmc` is the caller's own `PMCEngine.current` result, when it has one.
    @MainActor
    static func current(store: TrainingDataStore? = nil, today: Date = Date(), pmc: PMCResult? = nil) -> ATPPlan? {
        let store = store ?? .shared
        guard let params = store.atpParams() else { return nil }
        let pmc = pmc ?? PMCEngine.current(store: store, today: today, forecastDays: 0)
        // Completed TSS per week, for the "done" bars over the plan.
        var completed: [Date: Double] = [:]
        for d in pmc.dailyLoad {
            completed[TrainingVolume.weekStart(of: d.date), default: 0] += d.load.tss
        }
        let events = store.atpEvents()
        return build(params: params, events: events, overrides: store.atpOverrides(),
                     thresholds: store.latestSnapshot(), bikeSpeed: store.bikeRaceSpeed(for: events.flatMap(\.legs)),
                     history: pmc.endurancePoints, completedTSSByWeek: completed, today: today)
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
