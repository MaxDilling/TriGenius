import Testing
@testable import TriGenius

// Pins the run grade model: Minetti's cost polynomial over its flat cost, 3.6.

@Test func gradeFactor_flatIsOne() {
    #expect(GradeAdjustedPace.gradeFactor(0) == 1)
}

@Test func gradeFactor_matchesMinetti() {
    // +10 %: 5.968214 / 3.6; −10 %: 2.151706 / 3.6.
    #expect(abs(GradeAdjustedPace.gradeFactor(0.1) - 1.657837) < 1e-6)
    #expect(abs(GradeAdjustedPace.gradeFactor(-0.1) - 0.597696) < 1e-6)
}

@Test func gradeFactor_clampsAtThirtyPercent() {
    #expect(GradeAdjustedPace.gradeFactor(0.8) == GradeAdjustedPace.gradeFactor(0.3))
    #expect(GradeAdjustedPace.gradeFactor(-0.8) == GradeAdjustedPace.gradeFactor(-0.3))
}

@Test func adjusted_scalesSpeedAndKeepsDuration() {
    let out = GradeAdjustedPace.adjusted([(speed: 3, grade: 0.1, seconds: 4)])
    #expect(abs(out[0].value - 4.973512) < 1e-5)
    #expect(out[0].seconds == 4)
}

@Test func smoothedGrades_constantClimb() {
    // 10 m/s for 1 s each, +1 m per sample: 10 % throughout.
    let grades = GradeAdjustedPace.smoothedGrades((0..<4).map { (speed: 10, seconds: 1, altitude: Double($0)) })
    #expect(grades.allSatisfy { abs($0 - 0.1) < 1e-9 })
}

@Test func smoothedGrades_withoutHorizontalRunIsFlat() {
    #expect(GradeAdjustedPace.smoothedGrades([(speed: 0, seconds: 1, altitude: 0),
                                              (speed: 0, seconds: 1, altitude: 5)]) == [0, 0])
}
