import Foundation

// MARK: - Strength: one set table for the plan and the session
//
// A planned strength session (`stepsJSON`: exercise and rest steps, circuits as
// repeat blocks) keeps its structure (`blocks`); a recorded one
// (`details["strength"]["exercises"]`: consecutive sets grouped per exercise) is
// a flat set list (`rows`), paired set by set with its plan (`comparison`). Both
// are the same `SetRow`, so one table shows either.
//
// The review (flag only the sets that need the
// athlete's eye) matches on Garmin's exercise key (`ExerciseLibrary`'s
// `garminName`), which both sides carry verbatim — never on a name similarity.
// An exercise the plan didn't contain is not a discrepancy: improvising is
// allowed, and only a set that was *prescribed* can miss its prescription.
//
// Rests are where the watch asks for the reps it counted, so a top-level
// exercise always ends on one before the next step (`restAfter`) — until the lap
// button unless the plan says otherwise. Circuit members follow each other
// directly; their round ends on the circuit's round rest.

nonisolated enum StrengthSets {

    nonisolated enum Rest: Codable, Hashable, Sendable {
        case timed(seconds: Double)
        /// Until the athlete presses lap.
        case lapButton
    }

    /// How hard a set felt, as the athlete rated it right after — optional, and
    /// collected for a later use (reps in reserve for e1RM), shown nowhere yet.
    nonisolated enum Effort: String, Codable, CaseIterable, Sendable {
        case easy, right, hard
    }

    nonisolated struct SetRow: Codable, Hashable, Sendable {
        /// `ExerciseLibrary` id — a plan's, or an athlete-edited recorded set's.
        var exerciseId: String?
        /// As stored: the plan's display name, Garmin's key for a recorded set
        /// ("DUMBBELL_BICEPS_CURL"), or the athlete's custom name. Nil for a set
        /// the watch counted but couldn't name.
        var exerciseName: String?
        /// Garmin's category — present exactly when `exerciseName` is Garmin's key.
        var exerciseCategory: String?
        var reps: Int?
        /// A hold's target, or how long a recorded set took.
        var seconds: Double?
        /// Nil = bodyweight; negative = assistance taking weight off it.
        var weightKg: Double?
        /// Rest after this set; nil where none follows.
        var rest: Rest?
        var effort: Effort?
        /// The planned exercise (its `garminKey`) the athlete says a recorded set of another
        /// name was. It pairs the set with the plan; what was trained stays the set's own exercise.
        var plannedAs: String?
        /// The athlete's note on a planned exercise ("seat 4"), never a recorded set's.
        var note: String?

        /// Whether the weight may be negative (`Exercise.allowsAssistance`).
        var allowsAssistance: Bool {
            (exerciseId.flatMap(ExerciseLibrary.find(id:)) ?? exerciseName.flatMap(ExerciseLibrary.find(garminName:)))?
                .allowsAssistance == true
        }

        /// Set the weight as stepped to: 0, or below it without assistance, is bodyweight.
        mutating func setLoad(_ kg: Double) {
            weightKg = kg > 0 || (kg < 0 && allowsAssistance) ? kg : nil
        }

        /// Held for time rather than counted in reps.
        var isHold: Bool { reps == nil && seconds != nil }

        /// A timed rest, the only kind a recorded set carries.
        var restSeconds: Double? {
            get { if case .timed(let seconds) = rest { seconds } else { nil } }
            set { rest = newValue.map { .timed(seconds: $0) } }
        }

        /// The key plan and record pair on: Garmin's name for the exercise, else
        /// the stored name (an exercise Garmin's catalog lacks, or a custom one).
        var garminKey: String? {
            exerciseId.flatMap { ExerciseLibrary.find(id: $0)?.garminName } ?? exerciseName
        }

        /// The key a recorded set finds its plan by.
        var planKey: String? { plannedAs ?? garminKey }

        var title: String {
            if let exercise = exerciseId.flatMap(ExerciseLibrary.find(id:)) { return exercise.name }
            guard let name = exerciseName, !name.isEmpty else { return "Unnamed set" }
            guard exerciseCategory != nil else { return name }
            if let exercise = ExerciseLibrary.find(garminName: name) { return exercise.name }
            let words = name.replacingOccurrences(of: "_", with: " ").lowercased()
            return words.prefix(1).uppercased() + words.dropFirst()
        }

        /// Name the set after a library exercise, Garmin's key beside its id, so an edited
        /// set keeps the recorded shape.
        mutating func identify(as exercise: Exercise) {
            exerciseId = exercise.id
            exerciseName = exercise.garminName ?? exercise.name
            exerciseCategory = exercise.garminCategory
        }

        /// Same exercise as `other`, i.e. the two sets belong in one group.
        func sameExercise(as other: SetRow) -> Bool {
            exerciseId == other.exerciseId && exerciseName == other.exerciseName
                && exerciseCategory == other.exerciseCategory && plannedAs == other.plannedAs
        }
    }

    /// One table line: a set, and beside a recorded set the one planned for it.
    nonisolated struct Line: Hashable, Sendable {
        /// What was done — in a plan, what is prescribed. Nil for a planned set
        /// nothing was recorded for.
        var set: SetRow?
        /// The prescribed set a recorded one is matched to.
        var plan: SetRow?
        /// Counted differently than prescribed, or not counted at all.
        var isFlagged = false

        var title: String { (set ?? plan)?.title ?? "" }
    }

    nonisolated enum Item: Hashable, Sendable {
        case exercise([Line])
        case rest(Rest)

        var lines: [Line] {
            if case .exercise(let lines) = self { return lines }
            return []
        }
    }

    /// One plan step — or a whole recorded session. `rounds` > 1 is a circuit.
    nonisolated struct Block: Hashable, Sendable {
        var rounds = 1
        var roundRestSeconds: Double?
        var items: [Item]
    }

    /// The plan as written: circuits stay one block, a rest step stays its own
    /// item. An exercise rests between its own sets — the push encoding
    /// (`GarminWorkoutBuilder`) drops the last set's rest — and then for its
    /// `restAfter`.
    static func blocks(planned steps: [[String: Any]]) -> [Block] {
        steps.indices.compactMap { index in
            let step = steps[index]
            guard let children = step["repeat_steps"] as? [[String: Any]] else {
                return item(step).map { Block(items: [$0] + [restAfter(steps, at: index).map(Item.rest)].compactMap { $0 }) }
            }
            let items = children.compactMap(item)
            guard !items.isEmpty else { return nil }
            return Block(rounds: max(1, Coerce.int(step["repeat_count"]) ?? 1),
                         roundRestSeconds: Coerce.double(step["rest_between_rounds_seconds"]),
                         items: items)
        }
    }

    private static func item(_ step: [String: Any]) -> Item? {
        switch step["type"] as? String {
        case "rest":
            if Coerce.token(step["end_condition"] as? String) == "lap_button" { return .rest(.lapButton) }
            return Coerce.double(step["duration_seconds"]).map { .rest(.timed(seconds: $0)) }
        case "exercise":
            let sets = step["sets"] as? [[String: Any]] ?? []
            guard !sets.isEmpty else { return nil }
            return .exercise(sets.enumerated().map { index, set in
                Line(set: SetRow(exerciseId: step["exercise_id"] as? String,
                                 exerciseName: step["exercise_name"] as? String,
                                 exerciseCategory: step["exercise_category"] as? String,
                                 reps: Coerce.int(set["reps"]),
                                 seconds: Coerce.double(set["duration_seconds"]),
                                 weightKg: Coerce.double(set["weight_kg"]),
                                 rest: index < sets.count - 1 ? rest(ofSet: set) : nil,
                                 note: step["note"] as? String))
            })
        default:
            return nil
        }
    }

    /// A planned set's rest: until lap (`rest_until_lap`) or `rest_seconds`.
    static func rest(ofSet set: [String: Any]) -> Rest? {
        set["rest_until_lap"] as? Bool == true ? .lapButton : Coerce.double(set["rest_seconds"]).map { .timed(seconds: $0) }
    }

    /// The rest after the exercise at `index` of a plan's top-level steps:
    /// `rest_after` is `lap_button` (also when absent), `timed`
    /// (`rest_after_seconds`) or `none`. Nil for anything but an exercise, and
    /// when the next step is a rest of its own.
    static func restAfter(_ steps: [[String: Any]], at index: Int) -> Rest? {
        let step = steps[index]
        guard step["type"] as? String == "exercise",
              !(steps.indices.contains(index + 1) && steps[index + 1]["type"] as? String == "rest") else { return nil }
        switch step["rest_after"] as? String ?? "lap_button" {
        case "lap_button": return .lapButton
        case "timed": return Coerce.double(step["rest_after_seconds"]).map { .timed(seconds: $0) }
        default: return nil
        }
    }

    /// The exercise steps of a plan, a circuit's counted once per member rather
    /// than per round.
    static func exerciseCount(_ steps: [[String: Any]]) -> Int {
        steps.reduce(0) { total, step in
            if let children = step["repeat_steps"] as? [[String: Any]] { return total + exerciseCount(children) }
            return total + (step["type"] as? String == "exercise" ? 1 : 0)
        }
    }

    /// A plan's top-level rest steps folded into the exercise before them as its
    /// `rest_after` — a strength pause belongs to the exercise, not its own step.
    /// A rest that follows no exercise stays a step.
    static func foldingRests(_ steps: [[String: Any]]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for step in steps {
            guard step["type"] as? String == "rest", let last = out.indices.last,
                  out[last]["type"] as? String == "exercise" else { out.append(step); continue }
            if Coerce.token(step["end_condition"] as? String) == "lap_button" {
                out[last]["rest_after"] = nil
                out[last]["rest_after_seconds"] = nil
            } else if let seconds = Coerce.double(step["duration_seconds"]) {
                out[last]["rest_after"] = "timed"
                out[last]["rest_after_seconds"] = seconds
            } else {
                out.append(step)
            }
        }
        return out
    }

    /// A recorded session as plan steps: one exercise step per run of sets of
    /// one exercise, each set as recorded. What `plan` prescribed for a set wins
    /// where the record can't stand for it: the exercise's note, every rest (one
    /// may have been skipped) and, on an auto-load exercise, the reps its weight is judged by.
    /// Unplanned, a rest is the recorded one rounded to 15 s — none when that
    /// leaves 0, a skipped rest — and the pause after an exercise its default
    /// (until lap).
    ///
    /// A circuit of the plan done for two rounds or more stays one (`rounds(of:)`).
    static func plannedSteps(performed rows: [SetRow], plan: [[String: Any]] = []) -> [[String: Any]] {
        let prescribed = StrengthSession.units(planned: plan).flatMap(\.sets)
        let auto = StrengthProgression.autoKeys(plan)
        let matches = matches(prescribed, rows)
        /// Whether the prescribed set at `index` is followed by one of its exercise.
        func continues(_ index: Int) -> Bool {
            index + 1 < prescribed.count && prescribed[index + 1].sameExercise(as: prescribed[index])
        }
        var out: [[String: Any]] = []
        var circuits = plan.filter { $0["repeat_steps"] != nil }
        /// The first row after the last circuit.
        var start = 0
        // Within a run: the rest between its sets, and its last matched set.
        var setRest: Rest?
        var lastMatch: Int?
        for (index, row) in rows.enumerated() where index >= start {
            if let found = circuits.indices.lazy.compactMap({ i in rounds(of: circuits[i], in: rows[index...]).map { (i, $0) } }).first {
                out.append(found.1.step)
                start = index + found.1.count
                circuits.remove(at: found.0)
                continue
            }
            let match = matches[index]
            let target = match.map { prescribed[$0] }
            let isAuto = target?.garminKey.map(auto.contains) == true
            let isFirst = index == start || !rows[index - 1].sameExercise(as: row)
            let isLast = index + 1 == rows.count || !rows[index + 1].sameExercise(as: row)
            let reps = isAuto ? target?.reps ?? row.reps : row.reps
            if isFirst { (setRest, lastMatch) = (nil, nil) }
            lastMatch = match ?? lastMatch
            if let match, continues(match) { setRest = prescribed[match].rest }

            var set: [String: Any] = [:]
            if let reps { set["reps"] = reps } else if let seconds = row.seconds { set["duration_seconds"] = seconds.rounded() }
            if let kg = row.weightKg { set["weight_kg"] = kg }
            switch setRest {
            case .lapButton: set["rest_until_lap"] = true
            case .timed(let seconds): set["rest_seconds"] = seconds
            case nil:
                if !isLast, let rest = row.restSeconds.map({ ($0 / 15).rounded() * 15 }), rest > 0 { set["rest_seconds"] = rest }
            }

            if isFirst {
                var step: [String: Any] = ["type": "exercise", "is_time_based": reps == nil && row.seconds != nil]
                if let id = row.exerciseId ?? target?.exerciseId ?? row.exerciseName.flatMap({ ExerciseLibrary.find(garminName: $0)?.id }) {
                    step["exercise_id"] = id
                } else {
                    step["exercise_name"] = row.exerciseName ?? row.title
                    if let category = row.exerciseCategory { step["exercise_category"] = category }
                }
                if isAuto { step["load"] = "auto" }
                if let note = target?.note { step["note"] = note }
                out.append(step)
            }
            out[out.count - 1]["sets"] = (out[out.count - 1]["sets"] as? [[String: Any]] ?? []) + [set]
            if isLast, let lastMatch, let end = (lastMatch..<prescribed.count).first(where: { !continues($0) }) {
                switch prescribed[end].rest {
                case .lapButton: break
                case .timed(let seconds):
                    out[out.count - 1]["rest_after"] = "timed"
                    out[out.count - 1]["rest_after_seconds"] = seconds
                case nil: out[out.count - 1]["rest_after"] = "none"
                }
            }
        }
        return out
    }

    /// `circuit`, a plan's repeat block, as `rows` begin with it: as many rounds as
    /// were done in full, and how many rows those are. Nil below two rounds.
    ///
    /// A block prescribes the same set every round. Where the rounds differed, a
    /// member takes the set it did most often, of equally frequent ones the latest —
    /// always reps and weight that were done together. On auto weight the plan's reps stay.
    private static func rounds(of circuit: [String: Any], in rows: ArraySlice<SetRow>) -> (step: [String: Any], count: Int)? {
        var children = circuit["repeat_steps"] as? [[String: Any]] ?? []
        let members = children.indices.flatMap { child in
            (item(children[child])?.lines ?? []).indices.map { (child: child, set: $0) }
        }
        let keys = children.compactMap(item).flatMap(\.lines).map { $0.set?.garminKey }
        guard !keys.isEmpty else { return nil }
        let done = zip(rows, rows.indices).prefix { row, index in
            row.planKey != nil && row.planKey == keys[(index - rows.startIndex) % keys.count]
        }.map(\.0)
        let rounds = done.count / keys.count
        guard rounds >= 2 else { return nil }
        for (position, member) in members.enumerated() {
            guard var sets = children[member.child]["sets"] as? [[String: Any]] else { continue }
            var work = (0..<rounds).map { round in
                let row = done[round * keys.count + position]
                return SetRow(reps: row.reps, seconds: row.reps == nil ? row.seconds?.rounded() : nil, weightKg: row.weightKg)
            }
            if StrengthProgression.isAuto(children[member.child]) {
                for i in work.indices { work[i].reps = Coerce.int(sets[member.set]["reps"]) ?? work[i].reps }
            }
            let counts = Dictionary(work.map { ($0, 1) }, uniquingKeysWith: +)
            guard let most = counts.values.max(), let typical = work.last(where: { counts[$0] == most }) else { continue }
            sets[member.set]["reps"] = typical.reps
            sets[member.set]["duration_seconds"] = typical.reps == nil ? typical.seconds : nil
            sets[member.set]["weight_kg"] = typical.weightKg
            children[member.child]["sets"] = sets
        }
        var step = circuit
        step["repeat_count"] = rounds
        step["repeat_steps"] = children
        return (step, rounds * keys.count)
    }

    /// The sets in an activity's `details`; empty without any.
    static func rows(details: [String: Any]) -> [SetRow] {
        rows(performed: (details["strength"] as? [String: Any])?["exercises"] as? [[String: Any]] ?? [])
    }

    /// A recorded session's `strength.exercises` as rows.
    static func rows(performed entries: [[String: Any]]) -> [SetRow] {
        entries.flatMap { entry in
            (entry["sets"] as? [[String: Any]] ?? []).map { set in
                SetRow(exerciseId: entry["exercise_id"] as? String,
                       exerciseName: entry["exercise_name"] as? String,
                       exerciseCategory: entry["exercise_category"] as? String,
                       reps: Coerce.int(set["reps"]),
                       seconds: Coerce.double(set["duration_seconds"]),
                       weightKg: Coerce.double(set["weight_kg"]),
                       rest: Coerce.double(set["rest_seconds"]).map { .timed(seconds: $0) },
                       effort: (set["effort"] as? String).flatMap(Effort.init),
                       plannedAs: entry["planned_as"] as? String)
            }
        }
    }

    /// Inverse of `rows(performed:)`: consecutive sets of one exercise regroup
    /// into one stored entry.
    static func entries(_ rows: [SetRow]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        var previous: SetRow?
        for row in rows {
            var set: [String: Any] = [:]
            if let reps = row.reps { set["reps"] = reps }
            if let seconds = row.seconds { set["duration_seconds"] = seconds }
            if let kg = row.weightKg { set["weight_kg"] = kg }
            if let rest = row.restSeconds { set["rest_seconds"] = rest }
            if let effort = row.effort { set["effort"] = effort.rawValue }
            if let previous, previous.sameExercise(as: row) {
                out[out.count - 1]["sets"] = (out[out.count - 1]["sets"] as? [[String: Any]] ?? []) + [set]
            } else {
                var entry: [String: Any] = ["sets": [set]]
                if let id = row.exerciseId { entry["exercise_id"] = id }
                if let name = row.exerciseName { entry["exercise_name"] = name }
                if let category = row.exerciseCategory { entry["exercise_category"] = category }
                if let plannedAs = row.plannedAs { entry["planned_as"] = plannedAs }
                out.append(entry)
            }
            previous = row
        }
        return out
    }

    /// Every prescribed set in the order the watch runs them — circuits unrolled
    /// round by round.
    static func plannedSets(_ steps: [[String: Any]]) -> [SetRow] {
        blocks(planned: steps).flatMap { block in
            Array(repeating: block.items.flatMap(\.lines).compactMap(\.set), count: block.rounds).flatMap { $0 }
        }
    }

    /// A recorded session as the coach reads it: one line per exercise, named by
    /// library id where one is known, each set as reps × weight
    /// ("back_squat: 5×60kg, 5×60kg, 4×60kg"). A bodyweight set is its rep count,
    /// a set without one its time ("45s").
    static func coachLines(performed entries: [[String: Any]]) -> [String] {
        var out: [(key: String, sets: [String])] = []
        for row in rows(performed: entries) {
            let key = row.exerciseId ?? row.exerciseName.flatMap { ExerciseLibrary.find(garminName: $0)?.id } ?? row.title
            var set = row.reps.map(String.init) ?? row.seconds.map { "\(Int($0.rounded()))s" } ?? "?"
            if let kg = row.weightKg { set += "×" + String(format: "%g", kg) + "kg" }
            if out.last?.key == key { out[out.count - 1].sets.append(set) } else { out.append((key, [set])) }
        }
        return out.map { "\($0.key): \($0.sets.joined(separator: ", "))" }
    }

    /// For every recorded set the index of the prescribed one it matches: each
    /// exercise's recorded sets consume its prescribed sets in order.
    private static func matches(_ prescribed: [SetRow], _ performed: [SetRow]) -> [Int?] {
        var queues: [String: ArraySlice<Int>] = [:]
        for (index, row) in prescribed.enumerated() {
            if let key = row.garminKey { queues[key, default: []].append(index) }
        }
        return performed.map { row in row.planKey.flatMap { queues[$0]?.popFirst() } }
    }

    /// A recorded session beside its plan: every recorded set in order, paired
    /// with the prescribed set it matches — each exercise's recorded sets consume
    /// its prescribed sets in order, so interleaved circuit rounds line up — then
    /// every prescribed set nothing was recorded for, after the last line of its
    /// exercise (at the end when the exercise wasn't recorded at all). A paired
    /// set is flagged when the plan prescribed a rep count and the watch counted
    /// a different one, or none.
    static func comparison(planned steps: [[String: Any]], performed: [SetRow]) -> [Line] {
        let prescribed = plannedSets(steps)
        let matches = matches(prescribed, performed)
        let matched = Set(matches.compactMap { $0 })
        var lines = zip(performed, matches).map { row, match -> Line in
            guard let plan = match.map({ prescribed[$0] }) else { return Line(set: row) }
            return Line(set: row, plan: plan, isFlagged: plan.reps != nil && row.reps != plan.reps)
        }
        for (index, plan) in prescribed.enumerated() where !matched.contains(index) {
            let last = plan.garminKey.flatMap { key in lines.lastIndex { ($0.set ?? $0.plan)?.planKey == key } }
            var plan = plan
            // Below sets of another name it stays in their group.
            if let done = last.flatMap({ lines[$0].set ?? lines[$0].plan }), done.plannedAs != nil {
                (plan.exerciseId, plan.exerciseName) = (done.exerciseId, done.exerciseName)
                (plan.exerciseCategory, plan.plannedAs) = (done.exerciseCategory, done.plannedAs)
            }
            lines.insert(Line(plan: plan), at: last.map { $0 + 1 } ?? lines.endIndex)
        }
        return lines
    }

    /// The planned exercises nothing was recorded for, each with its prescribed sets as a
    /// record holds them: without rests or a note, a library exercise by Garmin's key too.
    static func unrecorded(planned steps: [[String: Any]], performed: [SetRow]) -> [[SetRow]] {
        let recorded = Set(performed.compactMap(\.planKey))
        var out: [[SetRow]] = []
        for plan in plannedSets(steps) {
            guard let key = plan.garminKey, !recorded.contains(key) else { continue }
            var row = plan
            (row.rest, row.note) = (nil, nil)
            if let exercise = plan.exerciseId.flatMap(ExerciseLibrary.find(id:)) { row.identify(as: exercise) }
            if let index = out.firstIndex(where: { $0[0].sameExercise(as: row) }) { out[index].append(row) } else { out.append([row]) }
        }
        return out
    }

    /// By `garminKey`, the caption of each recorded exercise the plan has under another name.
    static func plannedCaptions(_ steps: [[String: Any]], performed: [SetRow]) -> [String: String] {
        let titles = Dictionary(plannedSets(steps).compactMap { row in row.garminKey.map { ($0, row.title) } }, uniquingKeysWith: { $1 })
        return performed.reduce(into: [:]) { names, row in
            if let key = row.garminKey, let title = row.plannedAs.flatMap({ titles[$0] }) { names[key] = "Planned as \(title)" }
        }
    }

    /// The first set of every recorded exercise the plan doesn't have, one of which an
    /// `unrecorded` one may be. An unnamed set isn't offered: naming it comes first.
    static func unplanned(planned steps: [[String: Any]], performed: [SetRow]) -> [SetRow] {
        let prescribed = Set(plannedSets(steps).compactMap(\.garminKey))
        var seen: Set<String> = []
        return performed.filter { row in
            guard let key = row.garminKey, let planKey = row.planKey, !prescribed.contains(planKey) else { return false }
            return seen.insert(key).inserted
        }
    }
}
