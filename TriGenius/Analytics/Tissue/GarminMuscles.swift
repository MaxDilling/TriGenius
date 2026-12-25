import Foundation

// MARK: - Garmin's muscle map
//
// The primary/secondary muscles Garmin's own exercise catalog assigns to each of its
// ~1500 exercises (`Assets/Exercises/garmin-muscles.json`, trimmed from
// `ref/garmin_api/exercises/Exercises.json`), keyed by category + name because 26
// names repeat across categories. It is the single source of an exercise's tissue
// groups: `ExerciseLibrary` resolves its entries through it, and a recorded set of
// an exercise outside the library still gets groups.
//
// Every one of Garmin's 17 muscles folds onto a group. The front of the trunk (abs,
// obliques) counts as Low back — the group that replaces "Core / low back" — and the
// chest as Shoulders, the joint a press loads. Garmin names no shin muscle.

nonisolated enum GarminMuscle: String, CaseIterable, Codable, Sendable {
    case calves = "CALVES", hamstrings = "HAMSTRINGS", quads = "QUADS", glutes = "GLUTES",
         abductors = "ABDUCTORS", hips = "HIPS", adductors = "ADDUCTORS", lowerBack = "LOWER_BACK",
         abs = "ABS", obliques = "OBLIQUES", lats = "LATS", traps = "TRAPS", shoulders = "SHOULDERS",
         chest = "CHEST", biceps = "BICEPS", triceps = "TRICEPS", forearm = "FOREARM"

    var label: String {
        switch self {
        case .lowerBack: "Lower back"
        case .forearm: "Forearms"
        default: rawValue.capitalized
        }
    }

    var group: TissueGroup {
        switch self {
        case .calves: return .calves
        case .hamstrings: return .hamstrings
        case .quads: return .quads
        case .glutes, .abductors: return .glutes
        case .hips: return .hipFlexors
        case .adductors: return .adductors
        case .lowerBack, .abs, .obliques: return .lowBack
        case .lats, .traps: return .upperBack
        case .shoulders, .chest: return .shoulders
        case .biceps: return .biceps
        case .triceps: return .triceps
        case .forearm: return .forearms
        }
    }
}

nonisolated enum GarminMuscles {

    static func muscles(category: String, name: String) -> (primary: [GarminMuscle], secondary: [GarminMuscle])? {
        guard let muscles = catalog[category]?[name], muscles.count == 2 else { return nil }
        return (muscles[0].compactMap(GarminMuscle.init), muscles[1].compactMap(GarminMuscle.init))
    }

    /// The groups `primary` and `secondary` fold onto; a group already primary is not secondary too.
    static func groups(primary: [GarminMuscle], secondary: [GarminMuscle]) -> (primary: [TissueGroup], secondary: [TissueGroup]) {
        let primaryGroups = unique(primary.map(\.group))
        return (primaryGroups, unique(secondary.map(\.group)).filter { !primaryGroups.contains($0) })
    }

    private static func unique(_ groups: [TissueGroup]) -> [TissueGroup] {
        groups.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private static let catalog: [String: [String: [[String]]]] = {
        guard let url = Bundle.main.url(forResource: "garmin-muscles", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: [String: [[String]]]].self, from: data)
        else { return [:] }
        return decoded
    }()
}

extension StrengthSets.SetRow {
    /// The set's exercise and the muscles it works — through the library (which carries
    /// the tendon flag) or, for an exercise outside it, Garmin's catalog. Nil for a set
    /// naming neither.
    nonisolated var workedMuscles: (exercise: Exercise?, primary: [GarminMuscle], secondary: [GarminMuscle])? {
        if let exercise = exerciseId.flatMap(ExerciseLibrary.find(id:)) ?? exerciseName.flatMap(ExerciseLibrary.find(garminName:)) {
            return (exercise, exercise.primaryMuscles, exercise.secondaryMuscles)
        }
        guard let exerciseCategory, let exerciseName,
              let muscles = GarminMuscles.muscles(category: exerciseCategory, name: exerciseName) else { return nil }
        return (nil, muscles.primary, muscles.secondary)
    }
}

/// The muscles an exercise's animation colours, by Garmin's names — finer than the
/// tissue groups, so a press shows the chest and a raise the shoulders.
nonisolated struct ExerciseMuscles: Sendable {
    var primary: Set<GarminMuscle>
    var secondary: Set<GarminMuscle>

    init(_ exercise: Exercise) {
        primary = Set(exercise.primaryMuscles)
        secondary = Set(exercise.secondaryMuscles)
    }

    /// The strongest role among `muscles`: 2 primary, 1 secondary, 0 neither.
    func level(_ muscles: [GarminMuscle]) -> Int {
        muscles.map { primary.contains($0) ? 2 : secondary.contains($0) ? 1 : 0 }.max() ?? 0
    }
}
