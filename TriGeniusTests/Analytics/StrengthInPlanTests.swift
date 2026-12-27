import Foundation
import Testing
@testable import TriGenius

// Pins how strength joins an existing season plan. Update alongside Analytics/StrengthInPlan.swift.

private func load(_ tss: Double, _ strength: Double) -> [DailyLoad] {
    [DailyLoad(date: .now, load: .init(tss: tss)), DailyLoad(date: .now, load: .init(strengthPoints: strength / 2, strengthTSS: strength / 2))]
}

@Test func strengthInPlan_proposesWhatTheAthleteDid() {
    // 22 of 100 points is nearest to 20 %, 23 to 25 %.
    #expect(abs(StrengthInPlan.proposedShare(load(78, 22), enduranceSports: 3) - 0.20) < 1e-9)
    #expect(abs(StrengthInPlan.proposedShare(load(77, 23), enduranceSports: 3) - 0.25) < 1e-9)
    #expect(StrengthInPlan.proposedShare([], enduranceSports: 3) == 0.2)
}

@Test func strengthInPlan_leavesEverySportAStep() {
    #expect(abs(StrengthInPlan.proposedShare(load(0, 100), enduranceSports: 3) - 0.85) < 1e-9)
    #expect(StrengthInPlan.proposedShare(load(100, 0), enduranceSports: 3) == 0.05)
}

@Test func strengthInPlan_raisesTheGoalsByWhatItAdds() {
    let scale = StrengthInPlan.scale(share: 0.2)
    #expect(scale(60) == 75)
    #expect(scale(450) == 563)   // 562.5
    #expect(scale(0) == 0)       // a week pinned as a break stays one
    // Strength alone, or none: nothing to hold.
    #expect(StrengthInPlan.scale(share: 1)(60) == 60)
    #expect(StrengthInPlan.scale(share: 0)(60) == 60)
}

/// 7 / 0.8 = 8.75, 7 / 0.95 = 7.37, 6 / 0.6 = 10 exactly; 0 is no limit.
@Test func strengthInPlan_raisesTheRampLimitUp() {
    #expect(StrengthInPlan.rampLimit(7, share: 0.2) == 9)
    #expect(StrengthInPlan.rampLimit(7, share: 0.05) == 8)
    #expect(StrengthInPlan.rampLimit(6, share: 0.4) == 10)
    #expect(StrengthInPlan.rampLimit(0, share: 0.2) == 0)
    #expect(StrengthInPlan.rampLimit(7, share: 1) == 7 && StrengthInPlan.rampLimit(7, share: 0) == 7)
}
