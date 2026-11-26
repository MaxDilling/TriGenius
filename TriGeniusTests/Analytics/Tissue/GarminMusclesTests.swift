import Testing
@testable import TriGenius

// Pins `ExerciseMuscles` and the group fold in `Analytics/Tissue/GarminMuscles.swift`:
// Garmin's own muscles where its catalog has the exercise, else the library's own.

/// Garmin's BARBELL_BENCH_PRESS: chest primary — kept apart from the shoulders the
/// tissue groups fold it into.
@Test func aPressColoursTheChestAsPrimary() throws {
    let muscles = ExerciseMuscles(try #require(ExerciseLibrary.find(id: "bench_press")))
    #expect(muscles.level([.chest]) == 2)
}

/// The ab crunch machine has no Garmin entry: its own abs primary — the lower back,
/// folded onto the same group, stays uncoloured.
@Test func anExerciseGarminLacksUsesItsOwnMuscles() throws {
    let muscles = ExerciseMuscles(try #require(ExerciseLibrary.find(id: "ab_crunch_machine")))
    #expect(muscles.primary == [.abs])
}

/// Abs primary, obliques and hips secondary: obliques fold onto Low back, already
/// primary, so only Hip flexors is left secondary.
@Test func aSecondaryMuscleOnAPrimaryGroupAddsNoGroup() {
    let groups = GarminMuscles.groups(primary: [.abs], secondary: [.obliques, .hips])
    #expect(groups.primary == [.lowBack] && groups.secondary == [.hipFlexors])
}
