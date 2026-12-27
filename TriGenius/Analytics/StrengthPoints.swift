import Foundation

// MARK: - Strength points
//
// What strength training adds to Fitness. Endurance is scored in TSS; a strength
// session in points: 3 per hard set, so ~18 sets in an hour come to 54, inside the
// 50–70 TSS an hour coaches enter by hand for general strength. A convention, not a
// measurement, and never called TSS. A session nobody recorded sets for has no points:
// its heart-rate TSS stands in for them in the strength part, named as what it is.
//
// Both run through the same EWMA (`PMCEngine`), so Fitness = endurance + strength, and the
// season plan and the weekly goals count their sum. Only what is said about a race reads
// the endurance part alone: squats never improve a marathon forecast.

/// What a session or a day adds to Fitness, its units kept apart.
nonisolated struct TrainingLoad: Codable, Equatable, Sendable {
    /// Endurance.
    var tss = 0.0
    var strengthPoints = 0.0
    /// The TSS of strength without sets: from heart rate once done, estimated in a plan.
    var strengthTSS = 0.0
    /// The TSS the athlete entered for strength without sets.
    var enteredStrengthTSS = 0.0

    /// The strength part.
    var strength: Double { strengthPoints + strengthTSS + enteredStrengthTSS }
    var total: Double { tss + strength }

    static func += (a: inout TrainingLoad, b: TrainingLoad) {
        a.tss += b.tss
        a.strengthPoints += b.strengthPoints
        a.strengthTSS += b.strengthTSS
        a.enteredStrengthTSS += b.enteredStrengthTSS
    }

    /// The one number of a sum over sports: "320 TSS", in points as soon as strength is in it.
    func sumLabel(approximate: Bool = false) -> String {
        "\(approximate ? "~" : "")\(Int(total.rounded())) \(strength > 0 ? "points" : "TSS")"
    }

    /// "320 TSS · 54 points · 35 strength TSS (HR)", only what there is; nil without load.
    /// A plan's strength TSS doesn't come from heart rate; `approximate` marks its
    /// estimated TSS with "~".
    func label(planned: Bool = false, approximate: Bool = false) -> String? {
        var parts: [String] = []
        let prefix = approximate ? "~" : ""
        if tss > 0 { parts.append("\(prefix)\(Int(tss.rounded())) TSS") }
        if strengthPoints > 0 { parts.append("\(Int(strengthPoints.rounded())) points") }
        if strengthTSS > 0 { parts.append("\(prefix)\(Int(strengthTSS.rounded())) strength TSS\(planned ? "" : " (HR)")") }
        if enteredStrengthTSS > 0 { parts.append("\(Int(enteredStrengthTSS.rounded())) strength TSS (entered)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

nonisolated enum StrengthPoints {

    static let perHardSet = 3.0
    /// An hour of strength, at the ~18 hard sets above: what turns an hour budget into a
    /// goal and a goal into a session's length.
    static let perHour = 54.0

    /// Points as hard sets, how a strength goal is shown.
    static func sets(_ points: Double) -> Int { Int((points / perHardSet).rounded()) }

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

    /// A session's load. `strengthSets` is nil for anything but strength, whose sets give
    /// points in place of its TSS, never both; without sets the TSS counts as strength.
    /// `entered` when the TSS is the athlete's own.
    static func load(tss: Double, entered: Bool = false, strengthSets: [StrengthSets.SetRow]?) -> TrainingLoad {
        guard let sets = strengthSets else { return TrainingLoad(tss: tss) }
        guard sets.isEmpty else { return TrainingLoad(strengthPoints: Double(hardSets(sets).count) * perHardSet) }
        return entered ? TrainingLoad(enteredStrengthTSS: tss) : TrainingLoad(strengthTSS: tss)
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

    var doneSets: Int { StrengthPoints.sets(done.strengthPoints) }
    /// What the week's strength without recorded sets already covers needs no sets.
    var neededSets: Int {
        Int((max(0, needed.strength - done.strengthTSS - done.enteredStrengthTSS) / StrengthPoints.perHardSet).rounded(.up))
    }
    var missingSets: Int { max(0, neededSets - doneSets) }
    var missingTSS: Int { max(0, Int((needed.tss - done.tss).rounded(.up))) }

    /// "9 more sets hold your strength"
    var strengthLine: String {
        missingSets == 0 ? "Strength held this week"
            : "\(missingSets) more hard \(missingSets == 1 ? "set holds" : "sets hold") your strength this week"
    }

    /// "3 of 9 hard sets · 35 TSS from heart rate"
    var strengthDetail: String {
        "\(doneSets) of \(neededSets) hard sets"
            + (done.strengthTSS > 0 ? " · \(Int(done.strengthTSS.rounded())) TSS from heart rate" : "")
            + (done.enteredStrengthTSS > 0 ? " · \(Int(done.enteredStrengthTSS.rounded())) TSS entered" : "")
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

    /// `tss` is the athlete's own number, not a computed one.
    var hasEnteredTSS: Bool { tssBasis == TSSCalculator.Basis.entered.label }

    /// What the completed session adds to Fitness.
    var trainingLoad: TrainingLoad { StrengthPoints.load(tss: tss ?? 0, entered: hasEnteredTSS, strengthSets: family == .strength ? recordedSets : nil) }

    /// What the plan adds to Fitness once done.
    @MainActor var plannedLoad: TrainingLoad {
        StrengthPoints.load(tss: resolvedTargetTSS, strengthSets: family == .strength ? plannedSets : nil)
    }
}
