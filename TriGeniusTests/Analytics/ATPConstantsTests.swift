import Foundation
import Testing
@testable import TriGenius

// Pins the Appendix B suggested-volume table (Analytics/ATPConstants.swift). One
// #expect per checked value; update alongside the table.

@Test func suggestedVolume_matchesAppendixB() throws {
    let marathon = try #require(ATPConstants.suggestedVolume(for: .marathon, strengthShare: 0))
    #expect(marathon.weeklyTSS == 440...990)
    #expect(marathon.targetCTL == 70...160)

    let sprint = try #require(ATPConstants.suggestedVolume(for: .triSprint, strengthShare: 0))
    #expect(sprint.weeklyTSS == 290...740)
    #expect(sprint.targetCTL == 40...105)

    // Steady-state identity (Appendix B note): Weekly TSS ÷ 7 ≈ Target CTL.
    let half = try #require(ATPConstants.suggestedVolume(for: .triHalf, strengthShare: 0))
    #expect(abs(half.weeklyTSS.upperBound / 7 - half.targetCTL.upperBound) < 10)
}

/// The table is endurance; a quarter of strength makes it three quarters of the plan.
@Test func suggestedVolume_leavesRoomForStrength() throws {
    let marathon = try #require(ATPConstants.suggestedVolume(for: .marathon, strengthShare: 0.25))
    #expect(marathon.weeklyTSS == 587...1320)
    #expect(marathon.targetCTL == 93...213)
    #expect(ATPConstants.suggestedVolume(for: .marathon, strengthShare: 1) == nil)
}
