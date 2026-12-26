import Testing
import Foundation
@testable import TriGenius

// Pins the one sentence on what a session loads.

private func sets(_ ids: String...) -> [StrengthSets.SetRow] {
    StrengthSets.plannedSets(ids.map { ["type": "exercise", "exercise_id": $0, "sets": [["reps": 8, "weight_kg": 40]]] })
}

@Test func tissueImpact_ofStrengthFollowsTheMuscleMap() {
    let rows = sets("back_squat")
    let impact = TissueImpact(sets: rows)
    let targets = TissueSession.targets(rows)
    #expect(Set(impact?.main ?? []) == Set(targets.filter { $0.value == .primary }.keys))
    #expect(Set(impact?.also ?? []) == Set(targets.filter { $0.value == .secondary }.keys))
    #expect(impact?.text == "Loads mainly quads and glutes; also hamstrings. Computed from the exercises.")
    #expect(TissueImpact(sets: []) == nil)
}

@Test func tissueImpact_ofEnduranceComesFromTheDose() {
    // Largest group: calves 2.0, quads 1.4, hamstrings 1.2, glutes 0.6, shins and hip flexors 0.5.
    #expect(TissueImpact(dose: TissueSession.endurance(.run, tl: 60))?.text
        == "Loads mainly calves, hamstrings and quads; also shins, glutes and hip flexors. Computed from sport and load.")
    // Largest: shoulders 1.6, half of it upper back 1.0, a quarter triceps 0.7 and forearms 0.5.
    #expect(TissueImpact(dose: TissueSession.endurance(.swim, tl: 60))?.text
        == "Loads mainly upper back and shoulders; also triceps and forearms. Computed from sport and load.")
    #expect(TissueImpact(dose: [.quads: .init(muscle: 10)])?.text == "Loads quads. Computed from sport and load.")
    #expect(TissueImpact(dose: TissueSession.endurance(.run, tl: 0)) == nil)
    #expect(TissueImpact(dose: [:]) == nil)
}
