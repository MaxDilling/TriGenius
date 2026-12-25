import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for the per-sport split (approach A). Update alongside
// Analytics/ATPSportSplit.swift.

@Test func sportSplit_evenRatio() {
    let r = ATPSportSplit.split(weeklyTSS: 100, ratio: [.bike: 1, .run: 1])
    #expect(r[.bike] == 50)
    #expect(r[.run] == 50)
}

@Test func sportSplit_floorRaisesAndRebalances() {
    // bike:swim = 3:1 of 100 → bike 75, swim 25. Swim floor 40 → swim fixed at 40,
    // bike rescaled to the remaining 60.
    let r = ATPSportSplit.split(weeklyTSS: 100, ratio: [.bike: 3, .swim: 1], floors: [.swim: 40])
    #expect(r[.swim] == 40)
    #expect(r[.bike] == 60)
}

/// Shares as the settings store them: 0.1 + 0.45 + 0.45000000000000007 is 1 or
/// 1.0000000000000002 depending on the order, which put swim on 39.5 or just below it.
@Test func sportSplit_roundingEdgeIsStable() {
    let shares: [(SportFamily, Double)] = [(.swim, 0.1), (.bike, 0.45), (.run, 0.45000000000000007)]
    // Different capacities order a dictionary's elements differently.
    for capacity in [3, 10, 50, 200, 1000] {
        var ratio = [SportFamily: Double](minimumCapacity: capacity)
        for (sport, share) in shares { ratio[sport] = share }
        #expect(ratio.total == 0.1 + 0.45 + 0.45000000000000007)
        #expect(ATPSportSplit.split(weeklyTSS: 395, ratio: ratio)[.swim] == 40)
    }
}

@Test func sportSplit_emptyWhenNoVolume() {
    #expect(ATPSportSplit.split(weeklyTSS: 0, ratio: [.bike: 1]).isEmpty)
    #expect(ATPSportSplit.split(weeklyTSS: 100, ratio: [:]).isEmpty)
}
