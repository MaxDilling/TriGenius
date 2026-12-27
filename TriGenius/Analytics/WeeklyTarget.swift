import Foundation

// MARK: - Weekly Target (Volume)
//
// The per-discipline weekly volume goal ("Wochensoll") the dashboard rings fill
// against. The base goal is the athlete's PLAN:
//   1. the ATP's weekly TSS for the week, divided across disciplines by
//      `ATPSportSplit` (the athlete's ratio + floors from `WeeklyStructure`);
//      falling back to
//   2. a heuristic from the athlete's weekly hour budget (`weeklyStructure`) when
//      there is no ATP yet.
// PLANNED workouts for the week (the scheduled-workout store) then only *raise*
// the goal — a week scheduled beyond the plan targets the larger volume — but a
// partially-scheduled week never pulls it below the plan.
//
// This keeps the rings honest: the goal is the plan, scheduling more commits to
// more, and planning a single light session doesn't shrink the weekly target.
//
// Every goal is in points: TSS for an endurance sport, strength points for strength, whose
// goal is shown in hard sets (`WeeklyAmount`). Strength has one from the moment it has a
// share of the week (`WeeklyStructure.countsStrength`).

struct WeeklyTarget: Sendable {
    /// Target training time for the week, in minutes.
    var durationMinutes: Double
    /// Target points for the week (0 = not set yet).
    var tss: Double
    /// Target distance for the week, in km (0 = not applicable, e.g. strength).
    var distanceKm: Double = 0
}

/// A sport's points as its goal is shown: TSS, or hard sets for strength.
struct WeeklyAmount {
    let value: Int
    let unit: String

    init(_ points: Double, of family: SportFamily) {
        value = family == .strength ? StrengthPoints.sets(points) : Int(points.rounded())
        unit = family == .strength ? "sets" : "TSS"
    }

    var text: String { "\(value) \(unit)" }
}

/// How a discipline's week is expected to close: what's already completed plus
/// what's still planned for the remaining days. The dashboard ring renders the
/// projection as a faded continuation of the actual arc; the proactive coach
/// compares it against the target to flag an at-risk week.
struct WeeklyProjection: Sendable {
    /// Completed so far this week.
    var actualTSS: Double = 0
    /// Some of `actualTSS` is strength nobody recorded sets for, so its sets are a conversion.
    var isSetsEstimated = false
    var actualKm: Double = 0
    /// Completed + still-planned for the remaining days (today excluded — today's
    /// load is already in `actual`, matching the PMC forecast which starts at
    /// tomorrow). Equals `actual` when nothing remains planned.
    var projectedTSS: Double = 0
    var projectedKm: Double = 0
    /// Cross-training credit (TSS only) borrowed from other disciplines' surplus,
    /// filling this discipline's ring past its own completed load. Rendered as a
    /// distinct arc segment so it reads as borrowed, not done. See
    /// `WeeklyTargets.applyCrossTrainingCredit`.
    var creditedTSS: Double = 0
    /// The same credit computed against the projected close (projected surpluses).
    var projectedCreditTSS: Double = 0
}

/// This week's rings: each discipline's target and projected close (cross-training
/// credit applied), and the disciplines that get a ring at all.
struct WeekTargets {
    let weekStart: Date
    let targets: [SportFamily: WeeklyTarget]
    let projections: [SportFamily: WeeklyProjection]
    let visibleFamilies: [SportFamily]

    func target(for family: SportFamily) -> WeeklyTarget {
        targets[family] ?? WeeklyTarget(durationMinutes: 0, tss: 0)
    }

    func projection(for family: SportFamily) -> WeeklyProjection {
        projections[family] ?? WeeklyProjection()
    }
}

enum WeeklyTargets {

    /// The one computation behind every reader of this week's rings — dashboard,
    /// Statistics, the AI insight, the widget and the background check.
    @MainActor
    static func thisWeek(weeklyStructure: WeeklyStructure, atpPlan: ATPPlan?, creditFactor: Double,
                         store: TrainingDataStore = .shared, today: Date = Date()) -> WeekTargets {
        let weekStart = TrainingVolume.weekStart(of: today)
        let weekEnd = Calendar.current.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let targets = targets(scheduled: store.asExpected(store.scheduledWorkouts(from: weekStart, to: weekEnd)),
                              weeklyStructure: weeklyStructure, atpPlan: atpPlan, referenceDate: today)
        var projections = projection(store: store, today: today)
        applyCrossTrainingCredit(targets: targets, into: &projections, factor: creditFactor,
                                 families: weeklyStructure.countedSports)
        return WeekTargets(weekStart: weekStart, targets: targets, projections: projections,
                           visibleFamilies: visibleFamilies(sportRatio: weeklyStructure.effectiveRatio))
    }

    // MARK: TSS estimation

    /// Rough TSS accrued per hour for a discipline, used to fill in a TSS target
    /// when a planned workout only specifies a duration (no structured steps for an
    /// intensity-based estimate — see `PlannedTSS`), or for the heuristic fallback.
    /// Derived from the same assumed intensity model so the flat fallback and the
    /// structured estimate stay consistent: 1 h at IF ⇒ IF² × 100 TSS.
    static func tssPerHour(_ family: SportFamily) -> Double {
        let f = PlannedTSS.assumedIF(family)
        return f * f * 100
    }

    /// What an hour of a sport adds to the week's points. A goal's hour of strength is one
    /// of hard sets, not the duration-only estimate of a plan without any.
    static func pointsPerHour(_ family: SportFamily) -> Double {
        family == .strength ? StrengthPoints.perHour : tssPerHour(family)
    }

    /// Estimate TSS from a duration when no explicit value is available.
    static func estimatedTSS(family: SportFamily, minutes: Double) -> Double {
        minutes / 60 * tssPerHour(family)
    }

    // MARK: Distance estimation

    /// Typical average speed (km/h) per discipline, used to back-estimate a weekly
    /// distance target when only a duration/TSS goal is known. Strength has none.
    private static func kmPerHour(_ family: SportFamily) -> Double {
        switch family {
        case .swim:     return 3
        case .bike:     return 28
        case .run:      return 10
        default:        return 0
        }
    }

    /// Estimate weekly distance (km) from a duration target.
    static func estimatedDistanceKm(family: SportFamily, minutes: Double) -> Double {
        minutes / 60 * kmPerHour(family)
    }

    // MARK: Heuristic fallback (no ATP yet)

    /// Flat volume multiplier on the weekly hour budget when there's no ATP to
    /// shape the week — `maxHours` is a ceiling, so the everyday goal sits below it.
    private static let heuristicVolumeFactor = 0.90
    /// The weekly hours of an athlete who hasn't set a budget yet: 8, or 3 with strength as the
    /// only sport, about 49 hard sets a week.
    private static func defaultWeeklyHours(_ weeklyStructure: WeeklyStructure) -> Int {
        Set(weeklyStructure.effectiveRatio.keys) == [.strength] ? 3 : 8
    }

    /// `share` divides the time budget here, not points — the only weekly total without an ATP.
    private static func heuristicTarget(for family: SportFamily, share: Double, weeklyStructure: WeeklyStructure) -> WeeklyTarget {
        let hours = Double(weeklyStructure.maxHours ?? defaultWeeklyHours(weeklyStructure))
        let minutes = hours * 60 * heuristicVolumeFactor * share
        return WeeklyTarget(durationMinutes: minutes.rounded(),
                            tss: (minutes / 60 * pointsPerHour(family)).rounded(),
                            distanceKm: estimatedDistanceKm(family: family, minutes: minutes).rounded())
    }

    // MARK: ATP-fed base goal

    /// The week's base goal per sport with a share (`effectiveRatio`). When the ATP sets the
    /// week's points, divide them by that ratio + floors (`ATPSportSplit`) and back-estimate
    /// each sport's duration/distance, a week pinned to 0 having no goal at all; otherwise fall
    /// back to the hour-budget heuristic.
    /// A race's legs belong to their own sports, so only the training around it is divided.
    private static func baseTargets(weeklyStructure: WeeklyStructure, atpWeek: ATPWeekPlan?) -> [SportFamily: WeeklyTarget] {
        var out: [SportFamily: WeeklyTarget] = [.other: WeeklyTarget(durationMinutes: 0, tss: 0)]
        let ratio = weeklyStructure.effectiveRatio
        if let week = atpWeek, week.isBreak {
            for family in SportFamily.selectable { out[family] = WeeklyTarget(durationMinutes: 0, tss: 0) }
        } else if let week = atpWeek, week.plannedTSS > 0 {
            let dist = ATPSportSplit.split(weeklyTSS: max(0, week.plannedTSS - (week.race?.tss ?? 0)), ratio: ratio,
                                           floors: weeklyStructure.sportFloors.filter { ratio[$0.key] != nil })
            for family in SportFamily.selectable {
                let tss = dist[family] ?? 0
                let minutes = (tss / pointsPerHour(family) * 60).rounded()
                let legs = ratio[family] == nil ? [] : week.race?.legs.filter { $0.sport == family } ?? []
                let km = estimatedDistanceKm(family: family, minutes: minutes) + legs.reduce(0) { $0 + $1.distanceMeters / 1000 }
                out[family] = WeeklyTarget(durationMinutes: legs.reduce(minutes) { $0 + $1.minutes }.rounded(),
                                           tss: legs.reduce(tss) { $0 + $1.tss }.rounded(), distanceKm: km.rounded())
            }
        } else {
            for family in SportFamily.selectable {
                out[family] = heuristicTarget(for: family, share: ratio[family] ?? 0, weeklyStructure: weeklyStructure)
            }
        }
        return out
    }

    // MARK: Public API

    /// Per-discipline weekly targets for the reference week. The base goal is the
    /// athlete's plan: the ATP's weekly TSS split across disciplines, falling back to
    /// a heuristic off the weekly hour budget when no ATP exists. `scheduled` are the
    /// planned workouts whose date falls in the displayed week; they only *raise* the
    /// goal — a week scheduled beyond the plan targets the larger volume. A partially
    /// scheduled week must NOT pull the goal below the plan, so the target is the
    /// per-metric max of (scheduled sum, plan target). This keeps the ring honest:
    /// planning a single 53-TSS run doesn't shrink a 90-TSS weekly goal down to 53.
    /// An endurance sport the athlete doesn't train has no target, scheduled or not.
    @MainActor
    static func targets(
        scheduled: [WorkoutRecord],
        weeklyStructure: WeeklyStructure,
        atpPlan: ATPPlan?,
        referenceDate: Date = Date()
    ) -> [SportFamily: WeeklyTarget] {
        var planned: [SportFamily: WeeklyTarget] = [:]
        for record in scheduled {
            for c in record.plannedContributions {
                var t = planned[c.family] ?? WeeklyTarget(durationMinutes: 0, tss: 0)
                t.durationMinutes += c.durationMinutes
                t.tss += record.family == .strength ? record.plannedLoad.total : c.tss
                t.distanceKm += c.distanceKm
                planned[c.family] = t
            }
        }

        let weekStart = TrainingVolume.weekStart(of: referenceDate)
        let atpWeek = atpPlan?.weeks.first { $0.weekStart == weekStart }
        let base = baseTargets(weeklyStructure: weeklyStructure, atpWeek: atpWeek)

        var out: [SportFamily: WeeklyTarget] = [:]
        for family in SportFamily.allCases {
            let base = base[family] ?? WeeklyTarget(durationMinutes: 0, tss: 0)

            let isOff = SportFamily.triathlon.contains(family) && !weeklyStructure.trains(family)
            guard !isOff, let p = planned[family], p.durationMinutes > 0 || p.tss > 0 else {
                out[family] = base
                continue
            }
            // Scheduling raises the goal but never lowers it below the plan.
            let minutes = max(p.durationMinutes, base.durationMinutes)
            let tss = max(p.tss, base.tss).rounded()
            // Scheduled workouts carry their own (structured or estimated) distance;
            // the goal is the larger of the plan's stated distance and what's planned.
            let km = max(base.distanceKm, p.distanceKm).rounded()
            out[family] = WeeklyTarget(durationMinutes: minutes, tss: tss, distanceKm: km)
        }
        return out
    }

    /// The points the week of `date` has to reach, over all sports — `PlanStreak`'s goal. Nil
    /// without one: no season plan week, no hour budget of the athlete's own and nothing
    /// planned. The default budget behind the rings is no goal anyone set.
    @MainActor
    static func goal(scheduled: [WorkoutRecord], weeklyStructure: WeeklyStructure, atpPlan: ATPPlan?, weekOf date: Date) -> Double? {
        let weekStart = TrainingVolume.weekStart(of: date)
        let hasOwnGoal = weeklyStructure.maxHours != nil || atpPlan?.weeks.contains { $0.weekStart == weekStart } == true
        let points = hasOwnGoal
            ? targets(scheduled: scheduled, weeklyStructure: weeklyStructure, atpPlan: atpPlan, referenceDate: date).values.reduce(0) { $0 + $1.tss }
            : scheduled.reduce(0) { $0 + $1.plannedLoad.total }
        return points > 0 ? points : nil
    }

    // MARK: Projection (expected week close)

    /// Per-discipline projection for the current week: what's been completed plus
    /// what's still planned for the days that remain (today included). Reads the
    /// store directly so both the dashboard ring and the background proactive
    /// check share one rule. Planned workouts on PAST days are excluded (they can
    /// no longer be done as scheduled — a skipped session must not inflate the
    /// projection); a workout planned for today is excluded only if a session of
    /// the same discipline was already completed today, to avoid double-counting
    /// the same effort once it's been logged.
    @MainActor
    static func projection(
        store: TrainingDataStore,
        today: Date = Date()
    ) -> [SportFamily: WeeklyProjection] {
        let cal = Calendar.current
        let weekStart = TrainingVolume.weekStart(of: today)
        let weekEnd = cal.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let todayStart = cal.startOfDay(for: today)

        var out: [SportFamily: WeeklyProjection] = [:]

        // Completed so far this week.
        let weekCompleted = store.activities(from: weekStart, to: weekEnd)
        for record in weekCompleted {
            for c in record.sportContributions {
                var p = out[c.family] ?? WeeklyProjection()
                let load = record.family == .strength ? record.trainingLoad : TrainingLoad(tss: c.tss)
                p.actualTSS += load.total
                p.isSetsEstimated = p.isSetsEstimated || load.strength > load.strengthPoints
                p.actualKm += c.distanceKm
                out[c.family] = p
            }
        }

        // Still-planned for today + the remaining days. `openScheduledWorkouts`
        // drops plans whose completion has landed, so a done session isn't
        // double-counted against the projection.
        let stillPlanned = store.asExpected(store.openScheduledWorkouts(from: weekStart, to: weekEnd))
        for w in stillPlanned where cal.startOfDay(for: w.date) >= todayStart {  // past: can't still be done
            for c in w.plannedContributions {
                var p = out[c.family] ?? WeeklyProjection()
                p.projectedTSS += w.family == .strength ? w.plannedLoad.total : c.tss
                p.projectedKm += c.distanceKm
                out[c.family] = p
            }
        }

        // Fold the completed actuals into the projected totals.
        for (family, var p) in out {
            p.projectedTSS += p.actualTSS
            p.projectedKm += p.actualKm
            out[family] = p
        }
        return out
    }

    // MARK: Ring visibility

    /// The sports that currently have a training goal — those the athlete's
    /// `effectiveRatio` gives positive weight. A sport the plan doesn't program (ratio 0 /
    /// absent) gets no ring, even if a one-off session touched it. Gates the dashboard rings and the widget snapshot.
    static func visibleFamilies(sportRatio: [SportFamily: Double]) -> [SportFamily] {
        SportFamily.selectable.filter { (sportRatio[$0] ?? 0) > 0 }
    }

    // MARK: Cross-training credit

    /// Cross-training credit ("verbesserte Ringlogik"): training load is partly
    /// fungible, so surplus in one discipline should help fill another's ring
    /// instead of leaving it stubbornly empty. Above each discipline's target the
    /// surplus forms a pool = `factor × Σ surplus`, handed to the disciplines still
    /// short of target in proportion to their deficit (capped at each deficit; a
    /// discipline in surplus has no deficit, so it never credits itself). `factor`
    /// is athlete-configurable (0 = strict per-discipline, 1 = fully fungible).
    /// Computed once on the completed actuals and once on the projected close so the
    /// solid credited arc and its projected continuation stay consistent. TSS only —
    /// distance can't transfer across sports (3 km swim ≠ 3 km run). Single pass: any
    /// pool a capped discipline leaves unused is not redistributed (fine for four).
    /// `families` are the sports the week's goals count.
    static func applyCrossTrainingCredit(
        targets: [SportFamily: WeeklyTarget],
        into projections: inout [SportFamily: WeeklyProjection],
        factor: Double,
        families: [SportFamily] = SportFamily.triathlon
    ) {
        guard factor > 0 else { return }

        func credits(_ value: (WeeklyProjection) -> Double) -> [SportFamily: Double] {
            var surplus = 0.0, totalDeficit = 0.0
            var deficits: [SportFamily: Double] = [:]
            for f in families {
                let target = targets[f]?.tss ?? 0
                let v = projections[f].map(value) ?? 0
                surplus += max(0, v - target)
                let d = max(0, target - v)
                deficits[f] = d
                totalDeficit += d
            }
            let pool = factor * surplus
            guard pool > 0, totalDeficit > 0 else { return [:] }
            return deficits.mapValues { min($0, pool * $0 / totalDeficit) }
        }

        let actualCredits = credits { $0.actualTSS }
        let projectedCredits = credits { $0.projectedTSS }
        for f in families {
            let ac = actualCredits[f] ?? 0
            let pc = projectedCredits[f] ?? 0
            guard ac > 0 || pc > 0 || projections[f] != nil else { continue }
            var p = projections[f] ?? WeeklyProjection()
            p.creditedTSS = ac
            p.projectedCreditTSS = pc
            projections[f] = p
        }
    }
}
