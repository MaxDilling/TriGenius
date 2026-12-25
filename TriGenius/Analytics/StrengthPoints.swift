import Foundation

// MARK: - Strength points
//
// What strength training adds to Fitness. Endurance is scored in TSS; a strength
// session in points: 3 per hard set, so ~18 sets in an hour come to 54, inside the
// 50–70 TSS an hour coaches enter by hand for general strength. A convention, not a
// measurement, and never called TSS.
//
// Both run through the same EWMA (`PMCEngine`), so Fitness = endurance + strength.
// Whatever plans or forecasts endurance (the season plan, race day, weekly targets,
// the ramp rate) reads the endurance part alone.

/// What a session or a day adds to Fitness, its two units kept apart.
nonisolated struct TrainingLoad: Equatable, Sendable {
    var tss = 0.0
    var strengthPoints = 0.0

    var total: Double { tss + strengthPoints }

    static func += (a: inout TrainingLoad, b: TrainingLoad) {
        a.tss += b.tss
        a.strengthPoints += b.strengthPoints
    }

    /// "320 TSS", "54 points" or "320 TSS · 54 points"; nil without load.
    /// `approximate` marks an estimated TSS with "~".
    func label(approximate: Bool = false) -> String? {
        var parts: [String] = []
        if tss > 0 { parts.append("\(approximate ? "~" : "")\(Int(tss.rounded())) TSS") }
        if strengthPoints > 0 { parts.append("\(Int(strengthPoints.rounded())) points") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

nonisolated enum StrengthPoints {

    static let perHardSet = 3.0
    /// A set below this share of the exercise's heaviest set of the session is a warm-up.
    static let warmUpShare = 0.6

    /// The one rule of what counts as a hard set, for the points, the sets per muscle and
    /// the tissue dose alike: every set but stretches and warm-ups. Nothing recorded says
    /// how hard a bodyweight set was, so each counts, however light.
    static func hardSets(_ sets: [StrengthSets.SetRow]) -> [StrengthSets.SetRow] {
        var heaviest: [String: Double] = [:]
        for set in sets {
            if let key = set.garminKey, let kg = set.weightKg, kg > 0 { heaviest[key] = max(heaviest[key] ?? 0, kg) }
        }
        return sets.filter { set in
            guard !isStretch(set), set.exerciseCategory != "WARM_UP" else { return false }
            guard let kg = set.weightKg, kg > 0, let top = set.garminKey.flatMap({ heaviest[$0] }) else { return true }
            return kg >= top * warmUpShare
        }
    }

    /// The library's stretch, or any Garmin names as one ("STRETCH_CALF", "BICEPS_STRETCH").
    private static func isStretch(_ set: StrengthSets.SetRow) -> Bool {
        set.exerciseId.flatMap(ExerciseLibrary.find(id:))?.category == .stretch
            || (set.exerciseCategory != nil && set.exerciseName?.contains("STRETCH") == true)
    }

    /// A session's load: its sets' points in place of its TSS, never both. A session
    /// without sets — every endurance one, and strength nobody recorded sets for — keeps its TSS.
    static func load(tss: Double, sets: [StrengthSets.SetRow]) -> TrainingLoad {
        sets.isEmpty ? TrainingLoad(tss: tss)
                     : TrainingLoad(strengthPoints: Double(hardSets(sets).count) * perHardSet)
    }
}

// MARK: - Holding Fitness

/// What the week takes for each part of Fitness to end where it began. A part is the
/// average daily load, so holding it takes seven times itself; spread evenly over the
/// days that is exact.
nonisolated struct WeeklyHold: Equatable, Sendable {
    /// The week's load so far, and what holds both parts.
    var done = TrainingLoad()
    var needed: TrainingLoad

    init?(_ result: PMCResult, today: Date = Date()) {
        let weekStart = TrainingVolume.weekStart(of: today)
        guard let before = result.points.last(where: { $0.date < weekStart }) else { return nil }
        needed = TrainingLoad(tss: before.endurance.ctl * 7, strengthPoints: before.strength.ctl * 7)
        for day in result.dailyLoad where day.date >= weekStart { done += day.load }
    }

    var doneSets: Int { Int((done.strengthPoints / StrengthPoints.perHardSet).rounded()) }
    var neededSets: Int { Int((needed.strengthPoints / StrengthPoints.perHardSet).rounded(.up)) }
    var missingSets: Int { max(0, neededSets - doneSets) }
    var missingTSS: Int { max(0, Int((needed.tss - done.tss).rounded(.up))) }

    /// "9 more sets hold your strength"
    var strengthLine: String {
        missingSets == 0 ? "Strength held this week"
            : "\(missingSets) more hard \(missingSets == 1 ? "set holds" : "sets hold") your strength this week"
    }
}

// MARK: - Records

extension WorkoutRecord {
    /// The sets recorded in a strength session; empty for anything else.
    var recordedSets: [StrengthSets.SetRow] {
        guard family == .strength else { return [] }
        return StrengthSets.rows(performed: (details["strength"] as? [String: Any])?["exercises"] as? [[String: Any]] ?? [])
    }

    /// The sets a strength plan prescribes; empty for anything else.
    @MainActor var plannedSets: [StrengthSets.SetRow] {
        family == .strength ? StrengthSets.plannedSets(WorkoutPayloadBuilder.parseSteps(stepsJSON) ?? []) : []
    }

    /// What the completed session adds to Fitness.
    var trainingLoad: TrainingLoad { StrengthPoints.load(tss: tss ?? 0, sets: recordedSets) }

    /// What the plan adds to Fitness once done.
    @MainActor var plannedLoad: TrainingLoad { StrengthPoints.load(tss: resolvedTargetTSS, sets: plannedSets) }
}
