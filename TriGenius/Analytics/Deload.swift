import Foundation

// MARK: - Deload: a lighter version of a planned session
//
// In a recovery week of the season plan, or where the athlete says so, a plan is
// lightened once, when its day is due (`PlanResolution.isDue`), after its automatic
// weights are set.
//
// Strength: every other set goes, so a pyramid keeps its shape; a circuit does half
// its rounds instead. Automatic weights drop 10 %, rounded to the equipment's step;
// a weight the athlete typed stays, and so do the reps.
//
// Endurance: about 35 % less in the main part, at unchanged targets. A repeat block
// loses repeats; one of two repeats or fewer, and a step on its own, gets shorter
// work instead. Warm-up, cool-down and the recoveries between work steps stay.
//
// How often: `WorkoutRecord.deloadState`. "applied" is what keeps a second pass, a
// later edit or a new season plan from cutting the same session again.

enum Deload {

    /// `WorkoutRecord.deloadState`.
    enum State: String {
        /// Lighter in the season plan's recovery weeks.
        case season = ""
        case on, off
        /// The stored steps are the lighter ones.
        case applied
    }

    static let weightShare = 0.9
    static let enduranceShare = 0.65

    /// Yoga, classes and the like have a fixed length and stay as they are.
    static func covers(_ family: SportFamily) -> Bool {
        [.strength, .swim, .bike, .run].contains(family)
    }

    /// Whether a session on `date` is to be lightened. `recovery` are the season plan's
    /// recovery weeks, by their Monday. What is past stays as it was planned.
    static func isPending(_ state: State, family: SportFamily, date: Date, recovery: Set<Date>, now: Date = .now) -> Bool {
        guard covers(family), date >= Calendar.current.startOfDay(for: now) else { return false }
        return switch state {
        case .on: true
        case .season: recovery.contains(TrainingVolume.weekStart(of: date))
        case .off, .applied: false
        }
    }

    /// What is done to a session with these steps: "half the sets, automatic weights −10 %".
    static func summary(_ steps: [[String: Any]], family: SportFamily) -> String {
        guard family == .strength else { return "main part about 35\u{00A0}% shorter" }
        guard PlannedTSS.isExerciseList(steps) else { return "half the time" }
        return StrengthProgression.autoKeys(steps, frozen: true).isEmpty ? "half the sets" : "half the sets, automatic weights −10\u{00A0}%"
    }

    /// When a session on `date` that is to be lightened will be: "From Jan 2". One already
    /// `sent` to the watch waits for that connection, so the text names it.
    static func when(_ date: Date, sentTo target: String?) -> String {
        PlanResolution.isDue(date) ? target.map { "With the next sync to \($0)" } ?? "With the next sync"
            : "From \(PlanResolution.freezeDate(for: date).formatted(.dateTime.day().month(.abbreviated)))"
    }

    /// `data` (normalized `workout_data`) lightened, its duration and distance goals
    /// with it, by the share the steps lost.
    static func apply(to data: [String: Any], family: SportFamily, thresholds: PerformanceSnapshot) -> [String: Any] {
        guard covers(family), let steps = data["steps"] as? [[String: Any]] else { return data }
        let lighter = family == .strength ? strength(steps) : endurance(steps, family: family)
        var data = data
        data["steps"] = lighter

        func scale(_ key: String, _ amount: ([[String: Any]]) -> Double?) {
            guard let goal = Coerce.double(data[key]), let before = amount(steps), before > 0, let after = amount(lighter) else { return }
            data[key] = Int((goal * after / before).rounded())
        }
        scale("duration_minutes") {
            PlannedTSS.isExerciseList($0) ? Double(StrengthSets.plannedSets($0).count)
                : PlannedTSS.totalDurationSeconds(compactSteps: $0, family: family, thresholds: thresholds)
        }
        scale("distance_meters") { PlannedTSS.totalDistance(compactSteps: $0, family: family, thresholds: thresholds)?.meters }
        return data
    }

    // MARK: Strength

    private static func half(_ count: Int) -> Int { max(1, (count + 1) / 2) }

    private static func strength(_ steps: [[String: Any]]) -> [[String: Any]] {
        guard PlannedTSS.isExerciseList(steps) else { return steps.map { shortened($0, share: 0.5, family: .strength) } }
        return steps.map { lighterExercise($0, halvesSets: true) }
    }

    private static func lighterExercise(_ step: [String: Any], halvesSets: Bool) -> [String: Any] {
        var step = step
        if let children = step["repeat_steps"] as? [[String: Any]] {
            let rounds = Coerce.int(step["repeat_count"]) ?? 1
            step["repeat_count"] = half(rounds)
            step["repeat_steps"] = children.map { lighterExercise($0, halvesSets: halvesSets && rounds <= 1) }
            return step
        }
        guard var sets = step["sets"] as? [[String: Any]] else { return step }
        if halvesSets { sets = sets.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element) }
        if StrengthProgression.isAuto(step) || step["load"] as? String == "set",
           let exercise = (step["exercise_id"] as? String).flatMap(ExerciseLibrary.find(id:)),
           case let increments = StrengthProgression.weightSteps(exercise.equipment), !increments.isEmpty {
            for i in sets.indices {
                guard let kg = Coerce.double(sets[i]["weight_kg"]), kg > 0 else { continue }
                let increment = StrengthProgression.step(at: kg, increments)
                sets[i]["weight_kg"] = min(kg, max(increment, (kg * weightShare / increment).rounded() * increment))
            }
        }
        step["sets"] = sets
        return step
    }

    // MARK: Endurance

    private static func endurance(_ steps: [[String: Any]], family: SportFamily) -> [[String: Any]] {
        let kinds = steps.map { Coerce.token($0["type"] as? String, default: "interval") }
        // An easy session may be written as one "recovery" step: then that is the main part.
        let hasWork = kinds.contains { !["warmup", "cooldown", "recovery", "rest"].contains($0) }
        return zip(steps, kinds).map { step, kind in
            switch kind {
            case "warmup", "cooldown", "rest": step
            case "recovery" where hasWork: step
            default: lighterBlock(step, family: family)
            }
        }
    }

    private static func lighterBlock(_ step: [String: Any], family: SportFamily) -> [String: Any] {
        guard let children = step["repeat_steps"] as? [[String: Any]] else { return shortened(step, share: enduranceShare, family: family) }
        var step = step
        let count = Coerce.int(step["repeat_count"]) ?? 1
        if count > 2 {
            step["repeat_count"] = Int((Double(count) * enduranceShare).rounded())
        } else {
            step["repeat_steps"] = endurance(children, family: family)
        }
        return step
    }

    /// A step's time or distance at `share`, on a number one would write down.
    private static func shortened(_ step: [String: Any], share: Double, family: SportFamily) -> [String: Any] {
        var step = step
        func shorten(_ key: String, unit: (Double) -> Double) {
            guard let value = Coerce.double(step[key]), value > 0 else { return }
            let unit = unit(value * share)
            step[key] = Int(min(value, max(unit, (value * share / unit).rounded() * unit)))
        }
        shorten("duration_seconds") { $0 >= 1200 ? 300 : $0 >= 300 ? 60 : $0 >= 60 ? 15 : 5 }
        shorten("distance_meters") { $0 >= 1000 && family != .swim ? 100 : 50 }
        return step
    }
}
