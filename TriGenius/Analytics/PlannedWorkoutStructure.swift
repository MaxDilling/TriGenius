import SwiftUI

// MARK: - Planned workout structure (display model)
//
// Turns a planned workout's persisted compact steps
// (`WorkoutRecord.stepsJSON`) into a render-ready structure: a
// repeat-preserving step list with formatted extent/target strings, an estimated
// total distance, and abbreviated one-line summaries for compact rows. The step
// parsing and the distance/intensity math live in `PlannedTSS`; this layer only
// shapes and formats for the UI. Built from the same compact step shape both
// ingest paths produce (see `GarminService.compactSteps` and the coach's
// `add_workout`).

// MARK: Leaf + display step

/// One leaf (non-repeat) step of a planned workout, ready to display.
struct PlannedStepLeaf: Identifiable {
    let id = UUID()
    enum Extent {
        case duration(seconds: Double)
        case distance(meters: Double)
        /// Open-ended: the athlete ends it on the watch.
        case lapButton
    }

    /// Step type key, lowercased ("warmup", "interval", "recovery", "cooldown", …).
    let typeKey: String
    let extent: Extent
    /// "power" | "pace" | "speed" | "heart_rate" | "cadence", or nil for an untargeted step.
    let targetType: String?
    /// power: W · pace: sec (sec/km run/bike, sec/100 m swim) · speed: km/h · hr: bpm · cadence: rpm/spm.
    let targetLow: Double?
    let targetHigh: Double?

    var isRest: Bool { typeKey.contains("rest") || typeKey.contains("recover") }
}

/// A planned step in display order: a single leaf (`repeatCount == 1`) or a
/// repeated block, e.g. "3× (12 min @ 250–265 W / 4 min easy)".
struct PlannedDisplayStep: Identifiable {
    let id = UUID()
    let repeatCount: Int
    /// One leaf for a single step; the block body for a repeat.
    let steps: [PlannedStepLeaf]

    var isGroup: Bool { repeatCount > 1 }
    var leaf: PlannedStepLeaf? { repeatCount == 1 ? steps.first : nil }
    /// The first work (non-recovery) leaf of a block, used as its headline.
    var primaryWork: PlannedStepLeaf? { steps.first { !$0.isRest } ?? steps.first }
}

// MARK: Structure

struct PlannedWorkoutStructure {
    let family: SportFamily
    let steps: [PlannedDisplayStep]
    /// Estimated total distance in meters (pace-derived where possible). Surface
    /// only for distance disciplines (run / swim) where it reads naturally.
    let totalDistanceMeters: Double?
    /// How `totalDistanceMeters` was obtained (exact vs estimated). Nil alongside
    /// a nil distance.
    let distanceSource: DistanceSource?
    /// Estimated total duration in minutes, derived from the steps (distance steps
    /// converted via their pace target). Used as a duration fallback when the
    /// record carries no explicit `targetDurationMinutes`.
    let estimatedDurationMinutes: Double?
    /// Structure-shaped TSS estimate (`PlannedTSS.estimate`), the display fallback
    /// for records whose stored `targetTSS` predates the estimator.
    let estimatedTSS: Double?

    /// True when any step carries a real intensity target (power/pace/speed/HR —
    /// cadence isn't one). Distinguishes an intensity-based TSS estimate from one
    /// built purely from assumed IFs, which the UI labels "~".
    var hasIntensityTargets: Bool {
        steps.contains { $0.steps.contains { $0.targetType != nil && $0.targetType != "cadence" } }
    }

    /// Build from a record's persisted `stepsJSON`. Nil when there is no usable
    /// structure (empty steps, Garmin-Coach workouts, locally-created plans).
    /// `thresholds` feeds the estimators: untargeted steps convert between time
    /// and distance at the athlete's threshold speed (CSS / threshold pace).
    static func make(stepsJSON: String, family: SportFamily, thresholds: PerformanceSnapshot) -> PlannedWorkoutStructure? {
        guard let data = stepsJSON.data(using: .utf8),
              let compact = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !compact.isEmpty, !PlannedTSS.isExerciseList(compact) else { return nil }
        let steps = parse(compact)
        guard !steps.isEmpty else { return nil }
        let distance = PlannedTSS.totalDistance(compactSteps: compact, family: family, thresholds: thresholds)
        return PlannedWorkoutStructure(
            family: family,
            steps: steps,
            totalDistanceMeters: distance?.meters,
            distanceSource: distance?.source,
            estimatedDurationMinutes: PlannedTSS.totalDurationSeconds(compactSteps: compact, family: family, thresholds: thresholds).map { $0 / 60 },
            estimatedTSS: PlannedTSS.estimate(compactSteps: compact, family: family, thresholds: thresholds)
        )
    }

    // MARK: Parsing

    private static func parse(_ compact: [[String: Any]]) -> [PlannedDisplayStep] {
        var out: [PlannedDisplayStep] = []
        for step in compact {
            if let children = step["repeat_steps"] as? [[String: Any]] {
                let count = max(1, Coerce.double(step["repeat_count"]).map { Int($0) } ?? 1)
                let leaves = children.compactMap { leaf(from: $0) }
                guard !leaves.isEmpty else { continue }
                if count > 1 {
                    out.append(PlannedDisplayStep(repeatCount: count, steps: leaves))
                } else {
                    out.append(contentsOf: leaves.map { PlannedDisplayStep(repeatCount: 1, steps: [$0]) })
                }
            } else if let l = leaf(from: step) {
                out.append(PlannedDisplayStep(repeatCount: 1, steps: [l]))
            }
        }
        return out
    }

    private static func leaf(from step: [String: Any]) -> PlannedStepLeaf? {
        guard step["repeat_steps"] == nil else { return nil }   // nested repeats are rare; skip
        let typeKey = (step["type"] as? String)?.lowercased() ?? "interval"
        let extent: PlannedStepLeaf.Extent
        if Coerce.token(step["end_condition"] as? String) == "lap_button" {
            extent = .lapButton
        } else if let m = Coerce.double(step["distance_meters"]), m > 0 {
            extent = .distance(meters: m)
        } else if let s = Coerce.double(step["duration_seconds"]), s > 0 {
            extent = .duration(seconds: s)
        } else {
            return nil
        }
        var target = step["target_type"] as? String
        if target == "no_target" { target = nil }
        return PlannedStepLeaf(
            typeKey: typeKey, extent: extent,
            targetType: target,
            targetLow: Coerce.double(step["target_low"]),
            targetHigh: Coerce.double(step["target_high"])
        )
    }

    // MARK: Target formatting (needs family for pace units)

    /// Full target string for a step, e.g. "250–265 W", "4:30–4:50 /km",
    /// "145–155 bpm", "30–32 km/h", "85–90 rpm".
    func targetText(_ leaf: PlannedStepLeaf) -> String? {
        PlannedWorkoutFormat.target(type: leaf.targetType, low: leaf.targetLow, high: leaf.targetHigh, family: family)
    }

    // MARK: Summaries

    /// A short hint for compact rows describing the main set, e.g. "3×12'" or
    /// "5k + 4×20\"". Only shown for structured sessions with a repeat block (a
    /// plain steady session is already covered by its duration/distance + TSS);
    /// lists every work segment, skipping warm-up / cool-down / recovery.
    var compactHint: String? {
        guard steps.contains(where: { $0.isGroup }) else { return nil }
        let tokens = steps.compactMap(workToken)
        return tokens.isEmpty ? nil : tokens.joined(separator: " + ")
    }

    /// Compact token for a single step's work portion: "N×<abbrev>" for a repeat
    /// block, the bare abbrev for a standalone work leaf, nil for warm-up /
    /// cool-down / recovery / rest (kept out of the compact hint).
    private func workToken(_ step: PlannedDisplayStep) -> String? {
        if step.isGroup {
            guard let work = step.primaryWork else { return nil }
            return "\(step.repeatCount)×\(PlannedWorkoutFormat.abbrev(work))"
        }
        guard let leaf = step.leaf, !leaf.isRest,
              !leaf.typeKey.contains("warm"), !leaf.typeKey.contains("cool"),
              !leaf.typeKey.contains("recover") else { return nil }
        return PlannedWorkoutFormat.abbrev(leaf)
    }
}

// MARK: - Intensity category

/// The character of a planned session, derived from its intensity factor (IF).
/// IF comes from the standard `TSS = IF² × hours × 100`, so it can be computed
/// from the already-stored planned TSS + duration — no thresholds needed at the
/// view layer.
enum IntensityCategory: String, CaseIterable {
    case recovery, endurance, tempo, threshold, vo2max

    var label: String {
        switch self {
        case .recovery:  return "Recovery"
        case .endurance: return "Endurance"
        case .tempo:     return "Tempo"
        case .threshold: return "Threshold"
        case .vo2max:    return "VO₂max"
        }
    }

    var color: Color {
        switch self {
        case .recovery:  return Theme.Palette.success
        case .endurance: return Theme.Palette.info
        case .tempo:     return .yellow
        case .threshold: return Theme.Palette.warning
        case .vo2max:    return Theme.Palette.danger
        }
    }

    static func from(intensityFactor factor: Double) -> IntensityCategory {
        switch factor {
        case ..<0.55: return .recovery
        case ..<0.75: return .endurance
        case ..<0.85: return .tempo
        case ..<0.95: return .threshold
        default:      return .vo2max
        }
    }

    /// Derive from a planned TSS over a duration. Nil when either is non-positive.
    static func from(tss: Double, durationMinutes: Double) -> IntensityCategory? {
        guard tss > 0, durationMinutes > 0 else { return nil }
        let hours = durationMinutes / 60
        return from(intensityFactor: (tss / (hours * 100)).squareRoot())
    }
}

// MARK: - Formatting helpers

enum PlannedWorkoutFormat {

    /// Full extent text: "12 min", "1:30", "45 s", "400 m", "5 km", "Lap button".
    static func extent(_ leaf: PlannedStepLeaf) -> String {
        switch leaf.extent {
        case .distance(let meters): return distance(meters)
        case .duration(let seconds): return duration(seconds)
        case .lapButton: return "Lap button"
        }
    }

    /// Abbreviated extent for summaries: "12'", "30\"", "1:30", "400m", "5k", "lap".
    static func abbrev(_ leaf: PlannedStepLeaf) -> String {
        switch leaf.extent {
        case .distance(let m):
            if m >= 1000 {
                let km = m / 1000
                return km.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(km))k" : String(format: "%.1fk", km)
            }
            return "\(Int(m.rounded()))m"
        case .duration(let seconds):
            let s = Int(seconds.rounded())
            if s % 60 == 0 { return "\(s / 60)'" }
            if s < 60 { return "\(s)\"" }
            return MMSS.format(s)
        case .lapButton:
            return "lap"
        }
    }

    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s % 60 == 0 { return "\(s / 60) min" }
        if s < 60 { return "\(s) s" }
        return MMSS.format(s)
    }

    static func distance(_ meters: Double) -> String {
        if meters >= 2000 {
            let km = meters / 1000
            return km.truncatingRemainder(dividingBy: 1) == 0
                ? String(format: "%.0f km", km) : String(format: "%.1f km", km)
        }
        return "\(Int(meters.rounded())) m"
    }

    /// Target range text for a raw `target_type` key — the single target
    /// formatter every surface (detail views, summaries, chat diff cards) uses.
    /// Cadence: cycling counts crank revolutions (rpm), running and swimming
    /// count steps / strokes per minute (spm).
    static func target(type: String?, low: Double?, high: Double?, family: SportFamily) -> String? {
        switch type {
        case "power":      return range(low, high, unit: "W")
        case "heart_rate": return range(low, high, unit: "bpm")
        case "pace":       return paceRange(low, high, swim: family == .swim)
        case "speed":      return speedRange(low, high)
        case "cadence":    return range(low, high, unit: family == .bike ? "rpm" : "spm")
        default:           return nil
        }
    }

    /// A numeric target range, e.g. "250–265 W" (or "250 W" when low == high).
    static func range(_ low: Double?, _ high: Double?, unit: String) -> String? {
        let lo = low.map { Int($0.rounded()) }
        let hi = high.map { Int($0.rounded()) }
        switch (lo, hi) {
        case let (l?, h?) where l != h: return "\(min(l, h))–\(max(l, h)) \(unit)"
        case let (l?, _):               return "\(l) \(unit)"
        case let (_, h?):               return "\(h) \(unit)"
        default:                        return nil
        }
    }

    /// A pace target range in "m:ss" with the right per-distance unit. Pace is
    /// stored as seconds, smaller = faster, so the range reads fast–slow.
    static func paceRange(_ low: Double?, _ high: Double?, swim: Bool) -> String? {
        let unit = swim ? "/100m" : "/km"
        let lo = low.flatMap { $0 > 0 ? $0 : nil }
        let hi = high.flatMap { $0 > 0 ? $0 : nil }
        switch (lo, hi) {
        case let (l?, h?) where abs(l - h) >= 1:
            return "\(MMSS.format(min(l, h)))–\(MMSS.format(max(l, h))) \(unit)"
        case let (l?, _): return "\(MMSS.format(l)) \(unit)"
        case let (_, h?): return "\(MMSS.format(h)) \(unit)"
        default:          return nil
        }
    }

    /// A speed target range in km/h, e.g. "30–32 km/h" (or "30 km/h" when low == high).
    /// One decimal only when a value isn't whole, to stay compact.
    static func speedRange(_ low: Double?, _ high: Double?) -> String? {
        let lo = low.flatMap { $0 > 0 ? $0 : nil }
        let hi = high.flatMap { $0 > 0 ? $0 : nil }
        switch (lo, hi) {
        case let (l?, h?) where abs(l - h) >= 0.1:
            return "\(kmh(min(l, h)))–\(kmh(max(l, h))) km/h"
        case let (l?, _): return "\(kmh(l)) km/h"
        case let (_, h?): return "\(kmh(h)) km/h"
        default:          return nil
        }
    }

    private static func kmh(_ v: Double) -> String {
        v.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(v)) : String(format: "%.1f", v)
    }
}

// MARK: - WorkoutRecord display bridge
//
// The single source of truth for a planned workout's derived display values,
// shared by every compact row (Agenda, Calendar, Week) and the detail view so
// they stay consistent.

/// A planned workout's distance plus how it was derived (see `DistanceSource`).
struct PlannedDistance {
    var meters: Double
    var source: DistanceSource
}

extension WorkoutRecord {
    var family: SportFamily { SportFamily(sportKey: sport) }

    /// The plan still leaves values to the app — it waits to be frozen (`PlanResolution`).
    @MainActor var hasAutomaticValues: Bool {
        PlanResolution.isRelative(WorkoutPayloadBuilder.parseSteps(stepsJSON) ?? [])
    }

    var deload: Deload.State {
        get { Deload.State(rawValue: deloadState) ?? .season }
        set { deloadState = newValue.rawValue }
    }

    /// The plan will be lightened once its day is due — never a race or a provider's plan.
    @MainActor func awaitsDeload(_ recovery: Set<Date>) -> Bool {
        source == "local" && isPlanned && !isCompleted && Deload.isPending(deload, family: family, date: date, recovery: recovery)
    }

    /// The plan was lightened, or will be.
    @MainActor func isLighter(_ recovery: Set<Date>) -> Bool { deload == .applied || awaitsDeload(recovery) }

    /// The plan as it will be done: itself, or, while it still awaits its deload, a copy
    /// outside the store with the lighter content. For sums; the plan's own page shows
    /// what is stored.
    @MainActor func expected(_ recovery: Set<Date>, thresholds: PerformanceSnapshot) -> WorkoutRecord {
        guard awaitsDeload(recovery) else { return self }
        let data = Deload.apply(to: WorkoutPayloadBuilder.workoutData(from: self), family: family, thresholds: thresholds)
        let steps = data["steps"] as? [[String: Any]] ?? []
        let lighter = WorkoutRecord(
            id: id, source: source, date: date, sport: sport, name: name, startMinute: startMinute, isPlanned: true,
            targetDurationMinutes: Coerce.double(data["duration_minutes"]) ?? 0,
            targetDistanceMeters: Coerce.double(data["distance_meters"]) ?? 0,
            targetTSS: PlannedTSS.estimate(compactSteps: steps, family: family, thresholds: thresholds),
            stepsJSON: WorkoutPayloadBuilder.stepsJSON(steps), notes: notes, poolLengthMeters: poolLengthMeters)
        lighter.templateId = templateId
        lighter.deload = .applied
        return lighter
    }

    /// The library template a lightened plan can be rebuilt from.
    @MainActor var fullVersion: WorkoutTemplate? { templateId.flatMap(TrainingDataStore.shared.template(id:)) }

    /// The plan is one day of a repeating template.
    var isRecurring: Bool { Recurrence.slot(ofPlan: id) != nil }

    /// The plan is not pushed yet: it leaves values to the app, or the app planned it on its
    /// own (a series, a free day it filled) and its day is further off than
    /// `PlanResolution.freezeDays` — a series would fill the watch's limited schedule, and
    /// two devices planning the same day at once would push it twice.
    @MainActor var isHeld: Bool {
        hasAutomaticValues || ((isRecurring || WeekLayout.isFilled(planId: id)) && !PlanResolution.isDue(date)
            && !WriteTarget.allCases.contains { externalId(for: $0) != nil })
    }

    /// Parsed structured steps, when the workout carries any. Estimators inside
    /// read the athlete's latest thresholds (cached on the store), so the derived
    /// duration/distance/TSS are @MainActor like every other store read.
    @MainActor var structure: PlannedWorkoutStructure? {
        PlannedWorkoutStructure.make(stepsJSON: stepsJSON, family: family,
                                     thresholds: TrainingDataStore.shared.latestSnapshot())
    }

    /// A race slot's expected load per leg (`RaceLoad`), resolved from its ATP event
    /// against the current thresholds; nil for every other plan.
    @MainActor var raceLoad: [RaceLegLoad]? {
        guard source == TrainingDataStore.raceSource,
              let event = TrainingDataStore.shared.atpEvent(id: String(id.dropFirst("race:".count))) else { return nil }
        return TrainingDataStore.shared.raceLoad(event)
    }

    /// "Bike and Run"
    @MainActor var sportNames: String {
        let families = Set(plannedContributions.map(\.family))
        return families.isEmpty ? family.displayName
            : SportFamily.allCases.filter(families.contains).map(\.displayName).formatted(.list(type: .and))
    }

    /// What this plan contributes to each sport — itself, or one entry per race leg.
    /// The planned counterpart of `sportContributions`.
    @MainActor var plannedContributions: [SportContribution] {
        if let legs = raceLoad { return legs.map { .init(family: $0.sport, tss: $0.tss, distanceKm: $0.distanceMeters / 1000, durationMinutes: $0.minutes) } }
        return [.init(family: family, tss: resolvedTargetTSS, distanceKm: (plannedDistance?.meters ?? 0) / 1000, durationMinutes: plannedDurationMinutes)]
    }

    /// What `part` of the plan adds to Fitness once done.
    @MainActor func plannedLoad(of part: SportContribution) -> TrainingLoad {
        family == .strength ? plannedLoad : TrainingLoad(tss: part.tss)
    }

    /// Best planned duration in minutes. Prefers the structure-derived estimate,
    /// which converts distance-prescribed steps (e.g. a "4 km @ 5:40/km" interval)
    /// into time — something the stored `targetDurationMinutes` can't capture, so
    /// for mixed time+distance sessions it would otherwise undercount. Falls back
    /// to the explicit target when there is no structure.
    @MainActor var plannedDurationMinutes: Double {
        if let legs = raceLoad { return legs.reduce(0) { $0 + $1.minutes } }
        if let estimated = structure?.estimatedDurationMinutes, estimated > 0 { return estimated }
        return targetDurationMinutes
    }

    /// True when the planned TSS was built from default IFs (flat duration
    /// heuristic, a structure whose steps carry no intensity target, a race leg on
    /// the race curve) rather than resolved targets — the UI prefixes those with "~".
    @MainActor var isEstimatedTSS: Bool {
        if let legs = raceLoad { return legs.contains(where: \.isEstimated) }
        return structure?.hasIntensityTargets != true
    }

    /// Planned TSS — a race's expected load, else the stored target, else the
    /// structure-shaped estimate, else the flat duration heuristic.
    @MainActor var resolvedTargetTSS: Double {
        if let legs = raceLoad { return legs.reduce(0) { $0 + $1.tss }.rounded() }
        return targetTSS ?? structure?.estimatedTSS
            ?? WeeklyTargets.estimatedTSS(family: family, minutes: targetDurationMinutes)
    }

    /// Planned distance for the workout, with how it was derived: a race's leg
    /// distances, the structured steps when present (exact for distance-prescribed
    /// steps, pace-derived otherwise), else duration × the discipline's assumed
    /// speed — the same assumption the TSS fallback uses. Nil for sessions with no
    /// meaningful distance (strength/other, or no steps and no duration).
    @MainActor var plannedDistance: PlannedDistance? {
        if let legs = raceLoad {
            let meters = legs.reduce(0) { $0 + $1.distanceMeters }
            return meters > 0 ? PlannedDistance(meters: meters, source: .fixed) : nil
        }
        if let s = structure, let m = s.totalDistanceMeters, m > 0, let src = s.distanceSource {
            return PlannedDistance(meters: m, source: src)
        }
        guard family == .swim || family == .bike || family == .run else { return nil }
        let speed = PlannedTSS.assumedSpeedMPS(family, thresholds: TrainingDataStore.shared.latestSnapshot())
        let meters = targetDurationMinutes * 60 * speed
        return meters > 0 ? PlannedDistance(meters: meters, source: .estimatedFromDuration) : nil
    }

    /// Exercises a strength plan prescribes, circuits counted once per exercise
    /// rather than per round. 0 for an unstructured session (and for every
    /// endurance plan, whose structure is described by `structure` instead).
    @MainActor var plannedExerciseCount: Int {
        StrengthSets.exerciseCount(WorkoutPayloadBuilder.parseSteps(stepsJSON) ?? [])
    }

    /// Session character, derived from the planned TSS + duration.
    @MainActor var intensity: IntensityCategory? {
        IntensityCategory.from(tss: resolvedTargetTSS, durationMinutes: plannedDurationMinutes)
    }

    /// The shared "[segment •] duration • load [• interval hint]" line every
    /// compact planned-workout row shows. `uppercased` matches the Agenda styling.
    @MainActor
    func plannedSummaryLine(segment: TimeOfDaySegment? = nil,
                            uppercased: Bool = false) -> String {
        var parts: [String] = []
        if let segment { parts.append(segment.label) }
        if plannedDurationMinutes > 0 {
            let d = durationHM(plannedDurationMinutes)
            parts.append(uppercased ? d.uppercased() : d)
        }
        if let load = plannedLoad.label(planned: true, approximate: isEstimatedTSS) { parts.append(load) }
        if deload == .applied {
            parts.append("lighter")
        } else if awaitsDeload(TrainingDataStore.shared.recoveryWeeks()) {
            parts.append("gets lighter")
        }
        if let hint = structure?.compactHint { parts.append(hint) }
        // A strength plan's structure is its exercise list, which `structure`
        // (endurance-shaped) never sees — so name it here or the row reads empty.
        let exercises = plannedExerciseCount
        if exercises > 0 { parts.append("\(exercises) exercise\(exercises == 1 ? "" : "s")") }
        return parts.isEmpty ? "Target not set" : parts.joined(separator: "  •  ")
    }
}

// MARK: - Step display affordances

extension PlannedStepLeaf {
    /// Human label for the step type.
    var typeLabel: String {
        let k = typeKey
        if k.contains("warm") { return "Warm-up" }
        if k.contains("cool") { return "Cool-down" }
        if k.contains("recover") { return "Recovery" }
        if k.contains("rest") { return "Rest" }
        if k == "interval" || k == "active" || k == "main" || k == "work" { return "Interval" }
        return k.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// SF Symbol for the step type.
    var icon: String {
        let k = typeKey
        if k.contains("warm") { return "sunrise.fill" }
        if k.contains("cool") { return "sunset.fill" }
        if k.contains("recover") { return "wind" }
        if k.contains("rest") { return "pause.circle.fill" }
        return "bolt.fill"
    }
}
