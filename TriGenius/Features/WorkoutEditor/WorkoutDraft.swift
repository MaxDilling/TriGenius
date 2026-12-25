import Foundation

// MARK: - Workout editor draft
//
// Value-type form state for the manual workout editor, mapping 1:1 onto the
// compact `workout_data` schema the coach's scheduling tools use. Prefill parses
// a stored plan via `WorkoutPayloadBuilder`; save serializes back to the dict and
// routes through `DataSyncCoordinator.addPlan`/`updatePlan` — the same
// `WorkoutNormalizer` path as the coach, so both authors produce identical plans.
// Every value is held in the raw stored unit (pace seconds, speed km/h, meters,
// seconds); the views convert for display only.

/// The `workout_data.sport` schema enum.
enum EditorSport: String, CaseIterable, Identifiable {
    case running, cycling, indoorCycling = "indoor_cycling", swimming, strength, yoga, cardio, other

    var id: String { rawValue }
    var label: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized }
    var family: SportFamily { SportFamily(sportKey: rawValue) }

    /// A stored sport key: the exact schema token, else its `SportFamily`
    /// classification (Garmin-mirrored plans use keys like "lap_swimming").
    init(sportKey: String) {
        if let exact = EditorSport(rawValue: sportKey) { self = exact; return }
        switch SportFamily(sportKey: sportKey) {
        case .swim: self = .swimming
        case .bike: self = .cycling
        case .run: self = .running
        case .strength: self = .strength
        case .other: self = .other
        }
    }
}

/// Leaf step types ("repeat" is structural — `StepDraft.isRepeat`).
enum StepKind: String, CaseIterable, Identifiable {
    case warmup, interval, main, recovery, rest, cooldown

    var id: String { rawValue }
    var label: String {
        switch self {
        case .warmup: return "Warm-up"
        case .interval: return "Interval"
        case .main: return "Main"
        case .recovery: return "Recovery"
        case .rest: return "Rest"
        case .cooldown: return "Cool-down"
        }
    }
}

/// A top-level exercise's `rest_after` (`StrengthSets.restAfter`).
enum RestAfter: String {
    case lapButton = "lap_button", timed, none
}

enum StepEnd: String, CaseIterable, Identifiable {
    case time, distance, lapButton = "lap_button", fixedRest = "fixed_rest"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .time: return "Time"
        case .distance: return "Distance"
        case .lapButton: return "Lap button"
        case .fixedRest: return "Fixed rest"
        }
    }
}

enum StepTargetType: String, CaseIterable, Identifiable {
    case noTarget = "no_target", heartRate = "heart_rate", power, pace, speed, cadence

    var id: String { rawValue }
    var label: String {
        switch self {
        case .noTarget: return "None"
        case .heartRate: return "Heart rate"
        case .power: return "Power"
        case .pace: return "Pace"
        case .speed: return "Speed"
        case .cadence: return "Cadence"
        }
    }
}

enum SwimStroke: String, CaseIterable, Identifiable {
    case free, breaststroke, backstroke, butterfly, anyStroke = "any_stroke", drill, im

    var id: String { rawValue }
    var label: String {
        switch self {
        case .free: return "Free"
        case .breaststroke: return "Breaststroke"
        case .backstroke: return "Backstroke"
        case .butterfly: return "Butterfly"
        case .anyStroke: return "Any stroke"
        case .drill: return "Drill"
        case .im: return "IM"
        }
    }
}

// MARK: - Step draft

/// One prescribed set of an exercise.
struct SetDraft: Hashable {
    var reps: Int?
    /// A hold's time.
    var seconds: Double?
    /// Nil = bodyweight; negative = assistance.
    var weightKg: Double?
    /// The rest before the next set; nil where the plan names none.
    var rest: StrengthSets.Rest?

    /// Whether the two ask for the same work, whatever rest follows.
    func sameWork(as other: SetDraft) -> Bool {
        reps == other.reps && seconds == other.seconds && weightKg == other.weightKg
    }
}

extension SetDraft {
    init(dict: [String: Any]) {
        reps = Coerce.int(dict["reps"])
        seconds = Coerce.double(dict["duration_seconds"])
        weightKg = Coerce.double(dict["weight_kg"])
        rest = StrengthSets.rest(ofSet: dict)
    }

    init(row: StrengthSets.SetRow) {
        reps = row.reps
        seconds = row.reps == nil ? row.seconds : nil
        weightKg = row.weightKg
        rest = row.rest
    }

    var dict: [String: Any] {
        var d: [String: Any] = [:]
        if let reps { d["reps"] = reps }
        if let seconds { d["duration_seconds"] = seconds }
        if let weightKg { d["weight_kg"] = weightKg }
        switch rest {
        case .lapButton: d["rest_until_lap"] = true
        case .timed(let seconds): d["rest_seconds"] = seconds
        case nil: break
        }
        return d
    }
}

/// One editable step: a leaf, a repeat block over child steps, or an exercise
/// (strength only). Prefill keeps whatever nesting a stored plan carries; the
/// editor only *offers* repeats at the top level (matching the display layer
/// and the Garmin builder).
struct StepDraft: Identifiable {
    let id = UUID()
    var isRepeat = false
    // Leaf fields.
    var kind: StepKind = .interval
    var end: StepEnd = .time
    var durationSeconds = 600
    var distanceMeters: Double = 1000
    var stroke: SwimStroke?
    var targetType: StepTargetType = .noTarget
    /// Raw stored units: pace sec (sec/km, swim sec/100 m), speed km/h, power W,
    /// heart rate bpm, cadence rpm/spm.
    var targetLow: Double?
    var targetHigh: Double?
    /// The target as a share of the athlete's threshold (`PlanResolution`),
    /// in place of `targetLow`/`targetHigh`.
    var targetPercent: Double?
    // Repeat fields.
    var repeatCount = 4
    var skipLastRest = true
    var children: [StepDraft] = []
    /// Rest between rounds of a strength circuit. Endurance repeat blocks
    /// instead carry rest as an explicit "rest"/"recovery" child step with its
    /// own duration; a circuit's children are all exercises, so this is the
    /// only place that duration can live.
    var restBetweenRoundsSeconds = 60
    // Exercise fields (strength only).
    var isExercise = false
    /// Nil for an exercise `ExerciseLibrary` lacks.
    var exerciseId: String?
    /// As stored: a display name, or Garmin's key when `exerciseCategory` is set.
    var exerciseName = ""
    var exerciseCategory: String?
    /// True for holds (plank, wall sit, carries): a set has a time instead of a
    /// rep count.
    var exerciseIsTimeBased = false
    /// The athlete's own, such as "seat 4".
    var note = ""
    /// Never empty for an exercise.
    var sets: [SetDraft] = []
    /// Whether the editor shows each set with values of its own. Kept beside
    /// `isVaried`, so typing one set equal to the rest doesn't fold the row.
    var listsSets = false
    /// The weight is set from the last sessions (`StrengthProgression`).
    var autoLoad: Bool {
        get { load == "auto" }
        set { load = newValue ? "auto" : nil }
    }
    /// The stored marker; "set" (a frozen auto weight) survives an edit.
    private var load: String?
    /// On auto, with sessions to go by: `sets` then carry today's weight.
    private(set) var hasAutoWeight = false
    var restAfter: RestAfter = .lapButton
    var restAfterSeconds = 120

    init(isRepeat: Bool = false, kind: StepKind = .interval) {
        self.isRepeat = isRepeat
        self.kind = kind
        if isRepeat {
            children = [StepDraft(kind: .interval), StepDraft(kind: .recovery)]
        }
    }

    /// A fresh exercise step for `choice` with the sets of the latest session that
    /// had it, else 3 × 10 at the weight last planned for it. Its pause after waits
    /// for the lap button in a gym — the next station's wait can't be known — and
    /// runs a minute elsewhere.
    static func exercise(_ choice: ExerciseChoice, history: StrengthHistory) -> StepDraft {
        var step = StepDraft()
        step.isExercise = true
        if let place = StrengthProfile.stored.place, place != .gym {
            step.restAfter = .timed
            step.restAfterSeconds = 60
        }
        step.choose(choice, history: history)
        return step
    }

    static let defaultRest = StrengthSets.Rest.timed(seconds: 60)

    /// Point this exercise step at `choice`: its sets are the ones last done on it,
    /// reps and weight together, its note the one it had then. Never done, the
    /// prescription stays, at the weight
    /// last planned for it. The rests are always kept.
    mutating func choose(_ choice: ExerciseChoice, history: StrengthHistory) {
        let rest = setRest
        let last: StrengthHistory.Last?
        switch choice {
        case .library(let exercise):
            exerciseId = exercise.id
            exerciseName = exercise.name
            exerciseIsTimeBased = exercise.isTimeBased
            last = history.last[exercise.historyKey]
        case .custom(let name):
            exerciseId = nil
            exerciseName = name
            exerciseIsTimeBased = false
            last = history.last[name]
        }
        exerciseCategory = nil
        note = last?.sets[0].note ?? ""
        if let last {
            exerciseIsTimeBased = last.sets[0].isHold
            sets = last.sets.prefix(Self.setRange.upperBound).map(SetDraft.init(row:))
        } else {
            let planned = history.plannedWeightKg[exerciseId ?? exerciseName]
            sets = (sets.isEmpty ? Array(repeating: SetDraft(), count: 3) : sets).map {
                SetDraft(reps: exerciseIsTimeBased ? nil : $0.reps ?? 10, seconds: exerciseIsTimeBased ? $0.seconds ?? 30 : nil,
                         weightKg: planned, rest: $0.rest)
            }
        }
        if let rest {
            setRest = rest
        } else {
            for i in sets.indices where sets[i].rest == nil { sets[i].rest = Self.defaultRest }
        }
        listsSets = isVaried
        hasAutoWeight = false
        autoLoad = canAutoLoad
    }

    /// The library's exercise, also when the plan names it by Garmin's key.
    var exercise: Exercise? {
        exerciseId.flatMap(ExerciseLibrary.find(id:)) ?? (exerciseCategory == nil ? nil : ExerciseLibrary.find(garminName: exerciseName))
    }

    var choice: ExerciseChoice { exercise.map(ExerciseChoice.library) ?? .custom(exerciseTitle) }

    private var row: StrengthSets.SetRow {
        .init(exerciseId: exerciseId, exerciseName: exerciseName, exerciseCategory: exerciseCategory)
    }
    var exerciseTitle: String { row.title }
    /// The key its recorded sessions are found by.
    var garminKey: String { row.garminKey ?? exerciseName }

    var canAutoLoad: Bool { !exerciseIsTimeBased && StrengthProgression.canAuto(exerciseId: exerciseId) }

    var allowsAssistance: Bool { exercise?.allowsAssistance == true }

    /// Fit this exercise into a circuit: one set a round — its heaviest, so a
    /// warm-up set doesn't stand for the rest — straight on to the next member.
    mutating func joinCircuit() {
        if let top = sets.max(by: { ($0.weightKg ?? 0) < ($1.weightKg ?? 0) }) { sets = [top] }
        listsSets = false
        restAfter = .lapButton
    }

    // MARK: Sets

    static let setRange = 1...20

    /// Whether its sets ask for different work.
    var isVaried: Bool { sets.contains { !$0.sameWork(as: sets[0]) } }

    /// More sets repeat the last one; fewer drop it.
    var setCount: Int {
        get { sets.count }
        set {
            guard let last = sets.last else { return }
            let count = min(max(newValue, Self.setRange.lowerBound), Self.setRange.upperBound)
            if count > sets.count {
                let rest = setRest
                if last.rest == nil { sets[sets.count - 1].rest = rest }
                sets += Array(repeating: sets[sets.count - 1], count: count - sets.count)
            } else {
                sets.removeLast(sets.count - count)
            }
        }
    }

    /// The rest between this exercise's sets — the first where they differ.
    var setRest: StrengthSets.Rest? {
        get { sets.first?.rest }
        set { for i in sets.indices { sets[i].rest = newValue } }
    }

    /// Whether the rests between its sets differ. The last set's is never taken.
    var hasMixedRests: Bool { Set(sets.dropLast().map(\.rest)).count > 1 }

    mutating func removeSet(at index: Int) {
        guard sets.indices.contains(index), sets.count > 1 else { return }
        sets.remove(at: index)
        if sets.count == 1 { listsSets = false }
    }

    /// Give every set the work of the first.
    mutating func makeUniform() {
        listsSets = false
        for i in sets.indices { (sets[i].reps, sets[i].seconds, sets[i].weightKg) = (sets[0].reps, sets[0].seconds, sets[0].weightKg) }
    }

    /// The pause after this exercise; nil runs straight into the next one.
    var pauseAfter: StrengthSets.Rest? {
        get {
            switch restAfter {
            case .lapButton: return .lapButton
            case .timed: return .timed(seconds: Double(restAfterSeconds))
            case .none: return nil
            }
        }
        set {
            switch newValue {
            case .lapButton: restAfter = .lapButton
            case .timed(let seconds): restAfter = .timed; restAfterSeconds = Int(seconds)
            case nil: restAfter = .none
            }
        }
    }

    /// A circuit's rest between rounds — always timed.
    var roundRest: StrengthSets.Rest? {
        get { .timed(seconds: Double(restBetweenRoundsSeconds)) }
        set { if case .timed(let seconds) = newValue { restBetweenRoundsSeconds = Int(seconds) } }
    }

    /// A rest step's pause (one that follows no exercise, so it stays a step).
    var restStepPause: StrengthSets.Rest? {
        get { end == .lapButton ? .lapButton : .timed(seconds: Double(durationSeconds)) }
        set {
            end = newValue == .lapButton ? .lapButton : .time
            if case .timed(let seconds) = newValue { durationSeconds = Int(seconds) }
        }
    }

    /// Parse a compact step dict. An out-of-schema `type` token (e.g. Garmin's
    /// "other") shows as Interval in the editor — visible before anything is saved.
    init(dict: [String: Any]) {
        if (dict["type"] as? String) == "exercise" {
            isExercise = true
            exerciseId = dict["exercise_id"] as? String
            // A plan may carry only the id.
            exerciseName = exerciseId.flatMap(ExerciseLibrary.find(id:))?.name ?? dict["exercise_name"] as? String ?? ""
            exerciseCategory = exerciseId == nil ? dict["exercise_category"] as? String : nil
            sets = (dict["sets"] as? [[String: Any]] ?? []).map(SetDraft.init(dict:))
            exerciseIsTimeBased = dict["is_time_based"] as? Bool
                ?? (sets.first.map { $0.reps == nil && $0.seconds != nil } ?? false)
            if sets.isEmpty { sets = [SetDraft()] }
            listsSets = isVaried
            note = dict["note"] as? String ?? ""
            load = canAutoLoad ? dict["load"] as? String : nil
            restAfter = (dict["rest_after"] as? String).flatMap(RestAfter.init) ?? .lapButton
            restAfterSeconds = Coerce.int(dict["rest_after_seconds"]) ?? restAfterSeconds
            return
        }
        if let childDicts = dict["repeat_steps"] as? [[String: Any]] {
            isRepeat = true
            repeatCount = Coerce.int(dict["repeat_count"]) ?? 4
            skipLastRest = dict["skip_last_rest"] as? Bool ?? true
            restBetweenRoundsSeconds = Coerce.int(dict["rest_between_rounds_seconds"]) ?? restBetweenRoundsSeconds
            children = childDicts.map { StepDraft(dict: $0) }
            return
        }
        kind = (dict["type"] as? String).flatMap { StepKind(rawValue: Coerce.token($0)) } ?? .interval
        if let s = Coerce.double(dict["duration_seconds"]), s > 0 { durationSeconds = Int(s.rounded()) }
        if let m = Coerce.double(dict["distance_meters"]), m > 0 { distanceMeters = m }
        // Missing end_condition (some provider-mirrored steps): infer from the
        // present extent, mirroring WorkoutNormalizer.endCondition.
        end = (dict["end_condition"] as? String).flatMap { StepEnd(rawValue: Coerce.token($0)) }
            ?? (Coerce.double(dict["distance_meters"]) ?? 0 > 0 ? .distance : .time)
        stroke = (dict["stroke"] as? String).flatMap { SwimStroke(rawValue: Coerce.token($0)) }
        targetType = (dict["target_type"] as? String).flatMap { StepTargetType(rawValue: Coerce.token($0)) } ?? .noTarget
        targetLow = Coerce.double(dict["target_low"])
        targetHigh = Coerce.double(dict["target_high"])
        targetPercent = Coerce.double(dict["target_percent"])
    }

    /// Serialize back to the compact schema. Raw units, no conversion.
    func dict(swim: Bool) -> [String: Any] {
        if isExercise {
            var d: [String: Any] = [
                "type": "exercise",
                "exercise_name": exerciseName,
                "is_time_based": exerciseIsTimeBased,
                "sets": sets.map(\.dict),
            ]
            if let exerciseCategory { d["exercise_category"] = exerciseCategory }
            if let exerciseId { d["exercise_id"] = exerciseId }
            if let load { d["load"] = load }
            let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { d["note"] = note }
            if restAfter != .lapButton { d["rest_after"] = restAfter.rawValue }
            if restAfter == .timed { d["rest_after_seconds"] = restAfterSeconds }
            return d
        }
        if isRepeat {
            var d: [String: Any] = [
                "type": "repeat",
                "repeat_count": repeatCount,
                "skip_last_rest": skipLastRest,
                "repeat_steps": children.map { $0.dict(swim: swim) },
            ]
            // Exercise children have no rest-kind sibling step the way
            // endurance repeat blocks do, so a circuit's between-round rest
            // has nowhere else to live.
            if children.contains(where: { $0.isExercise }) {
                d["rest_between_rounds_seconds"] = restBetweenRoundsSeconds
            }
            return d
        }
        var d: [String: Any] = ["type": kind.rawValue, "end_condition": end.rawValue]
        switch end {
        case .distance: d["distance_meters"] = distanceMeters
        case .time, .fixedRest: d["duration_seconds"] = durationSeconds
        case .lapButton: break
        }
        if swim, let stroke { d["stroke"] = stroke.rawValue }
        if targetType != .noTarget, targetPercent != nil || targetLow != nil || targetHigh != nil {
            d["target_type"] = targetType.rawValue
            if let targetPercent {
                d["target_percent"] = targetPercent
            } else {
                if let targetLow { d["target_low"] = targetLow }
                if let targetHigh { d["target_high"] = targetHigh }
            }
        }
        return d
    }
}

extension Array where Element == StepDraft {
    /// Set every auto-load exercise's weight to the one its last sessions call for
    /// today (`StrengthProgression`) — the same steps the freeze resolves, so a
    /// circuit member is judged over all its rounds.
    mutating func applyAutoWeights(_ history: StrengthHistory) {
        let resolved = StrengthProgression.progressing(map { $0.dict(swim: false) }) { history.sessions[$0] ?? [] }
        for (i, dict) in zip(indices, resolved) { self[i].takeAutoWeights(from: dict, history) }
    }

    /// What the auto weights depend on.
    var autoInput: [StepDraft.AutoInput] { flatMap(\.autoInput) }
}

extension StepDraft {
    struct AutoInput: Hashable {
        let id: UUID, exerciseId: String?, isAuto: Bool, reps: [Int?], rounds: Int
    }

    fileprivate var autoInput: [AutoInput] {
        isRepeat ? children.autoInput + [.init(id: id, exerciseId: nil, isAuto: false, reps: [], rounds: repeatCount)]
            : [.init(id: id, exerciseId: exerciseId, isAuto: autoLoad, reps: sets.map(\.reps), rounds: 1)]
    }

    fileprivate mutating func takeAutoWeights(from dict: [String: Any], _ history: StrengthHistory) {
        if let childDicts = dict["repeat_steps"] as? [[String: Any]] {
            for (i, child) in zip(children.indices, childDicts) { children[i].takeAutoWeights(from: child, history) }
            return
        }
        hasAutoWeight = autoLoad && history.sessions[garminKey]?.first?.sets.contains { $0.weightKg != nil } == true
        guard hasAutoWeight else { return }
        for (i, set) in zip(sets.indices, dict["sets"] as? [[String: Any]] ?? []) { sets[i].weightKg = Coerce.double(set["weight_kg"]) }
    }
}

// MARK: - Workout draft

struct WorkoutDraft {
    var name = ""
    var sport: EditorSport = .running
    var date: Date
    var startMinute: Int?
    var durationMinutes: Int?
    var distanceMeters: Double?
    var poolLength: Int?
    var notes = ""
    var steps: [StepDraft] = []

    /// A fresh plan on `date`.
    init(date: Date, sport: EditorSport) {
        self.date = Calendar.current.startOfDay(for: date)
        self.sport = sport
    }

    /// Prefill from a `workout_data` dict — a stored plan's or a template's — on
    /// `date`. A strength rest step folds into the exercise before it.
    init(workoutData data: [String: Any], date: Date) {
        name = data["name"] as? String ?? ""
        sport = EditorSport(sportKey: data["sport"] as? String ?? "")
        self.date = Calendar.current.startOfDay(for: date)
        durationMinutes = Coerce.int(data["duration_minutes"]).flatMap { $0 > 0 ? $0 : nil }
        distanceMeters = Coerce.double(data["distance_meters"]).flatMap { $0 > 0 ? $0 : nil }
        poolLength = Coerce.int(data["pool_length"]).flatMap { $0 > 0 ? $0 : nil }
        notes = data["description"] as? String ?? ""
        steps = StrengthSets.foldingRests(data["steps"] as? [[String: Any]] ?? []).map { StepDraft(dict: $0) }
    }

    /// Prefill from a stored plan.
    @MainActor
    init(record: WorkoutRecord) {
        self.init(workoutData: WorkoutPayloadBuilder.workoutData(from: record), date: record.date)
        startMinute = record.startMinute
    }

    /// Serialize to the compact `workout_data` dict. The editor is a full-state
    /// form, so `steps` and `description` are always sent: an update merges over
    /// the stored plan, where an omitted key keeps its old value. An emptied step
    /// list deliberately hands the normalizer an empty array, which re-synthesizes
    /// the structure from the duration/distance goal (same as the coach path).
    func workoutData() -> [String: Any] {
        var d: [String: Any] = ["name": name, "sport": sport.rawValue]
        if let durationMinutes, durationMinutes > 0 { d["duration_minutes"] = durationMinutes }
        if let distanceMeters, distanceMeters > 0 { d["distance_meters"] = distanceMeters }
        if sport == .swimming, let poolLength, poolLength > 0 { d["pool_length"] = poolLength }
        d["description"] = notes
        d["steps"] = steps.map { $0.dict(swim: sport == .swimming) }
        return d
    }
    /// Everything the form edits, comparable.
    var fingerprint: Data? {
        var data = workoutData()
        data["date"] = date.timeIntervalSince1970
        data["start_minute"] = startMinute
        return try? JSONSerialization.data(withJSONObject: data, options: .sortedKeys)
    }
}
