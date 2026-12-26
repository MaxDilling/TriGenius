import Foundation

// MARK: - Tissue impact
//
// The one wording of what a session loads: the chat card and the strength card show it,
// and the coach quotes it from `get_workouts` instead of writing its own. A strength
// session reads its exercises' groups, the same the muscle map paints; every other one
// the groups its sport and load put a dose on.

nonisolated struct TissueImpact: Equatable, Sendable {
    let main: [TissueGroup]
    let also: [TissueGroup]
    private let basis: String

    /// Nil when no set is of a known exercise.
    init?(sets: [StrengthSets.SetRow]) {
        let targets = TissueSession.targets(sets)
        guard !targets.isEmpty else { return nil }
        main = TissueGroup.allCases.filter { targets[$0] == .primary }
        also = TissueGroup.allCases.filter { targets[$0] == .secondary }
        basis = "the exercises"
    }

    /// Nil without a dose: unknown load is not guessed.
    init?(dose: [TissueGroup: TissueDose]) {
        main = TissueSession.groups(dose, share: TissueConstants.mainShare)
        guard !main.isEmpty else { return nil }
        also = TissueSession.groups(dose, share: TissueConstants.loadsShare).filter { [main] in !main.contains($0) }
        basis = "sport and load"
    }

    var text: String {
        func list(_ groups: [TissueGroup]) -> String {
            groups.map { $0.label.lowercased() }.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        }
        let loads = main.isEmpty ? list(also) : also.isEmpty ? list(main) : "mainly \(list(main)); also \(list(also))"
        return "Loads \(loads). Computed from \(basis)."
    }
}
