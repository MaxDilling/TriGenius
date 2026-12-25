import Testing
import Foundation
@testable import TriGenius

// Pins when an improved marker is worth a moment on the dashboard, and above all when it
// is not.
struct MarkerMilestoneTests {

    private let now = Date()
    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private let estimate = MarkerReading.Basis.estimate(maxHR: 190)

    private func verdict(_ key: String, from: Double, to: Double, basis: MarkerReading.Basis? = nil,
                         massThen: Double? = nil, massNow: Double? = nil) -> MarkerMilestone.Verdict {
        let basis = basis ?? estimate
        return MarkerMilestone.verdict(key, baseline: .init(date: ago(30), basis: basis),
                                       then: .init(value: from, basis: basis, massKg: massThen),
                                       now: .init(value: to, basis: basis, massKg: massNow))
    }

    // MARK: Steps

    @Test func aFullStepIsAnImprovement() {
        #expect(verdict("vo2max_running", from: 50.2, to: 51.2) == .improved(from: 50.2, to: 51.2))
        #expect(verdict("cycling_ftp", from: 250, to: 255) == .improved(from: 250, to: 255))
        #expect(verdict("running_ftp", from: 300, to: 310, basis: .synced(rank: 2)) == .improved(from: 300, to: 310))
    }

    /// The baseline stays, so the parts add up.
    @Test func lessThanAStepWaits() {
        #expect(verdict("vo2max_running", from: 50.2, to: 51.1) == .wait)
        #expect(verdict("cycling_ftp", from: 250, to: 254) == .wait)
        #expect(verdict("vo2max_cycling", from: 55, to: 50) == .wait)
    }

    /// Stored as speed, judged in seconds: 4:50 to 4:45 /km counts, 4:50 to 4:46 does not,
    /// and slower never does.
    @Test func aPaceImprovesBySeconds() {
        let from = 1000.0 / 290
        #expect(verdict("lactate_threshold_speed", from: from, to: 1000.0 / 284.9)
                == .improved(from: from, to: 1000.0 / 284.9))
        #expect(verdict("lactate_threshold_speed", from: from, to: 1000.0 / 286) == .wait)
        #expect(verdict("lactate_threshold_speed", from: from, to: 1000.0 / 310) == .wait)
        #expect(verdict("swim_css_speed", from: 100.0 / 110, to: 100.0 / 107.9, basis: .synced(rank: 2))
                == .improved(from: 100.0 / 110, to: 100.0 / 107.9))
    }

    @Test func markersThatAreNotFitnessNeverCount() {
        for key in ["lactate_threshold_hr", "max_hr", "weight_kg", "w_prime", "resting_hr"] {
            #expect(verdict(key, from: 10, to: 100) == .wait)
        }
    }

    /// 4:50 to 4:40 is two steps, 250 to 255 W one.
    @Test func stepsCompareAcrossMarkers() {
        func steps(_ key: String, _ from: Double, _ to: Double) -> Double {
            MarkerMilestone(key: key, from: from, to: to, isEstimate: true, since: now).steps
        }
        #expect(abs(steps("lactate_threshold_speed", 1000.0 / 290, 1000.0 / 280) - 2) < 1e-9)
        #expect(steps("cycling_ftp", 250, 255) == 1)
    }

    // MARK: What must stay silent

    @Test func withoutABaselineItOnlySetsOne() {
        #expect(MarkerMilestone.verdict("cycling_ftp", baseline: nil, then: nil,
                                        now: .init(value: 300, basis: estimate)) == .rebase)
    }

    @Test func aManualEntryIsNeverAnImprovement() {
        #expect(verdict("cycling_ftp", from: 250, to: 280, basis: .manual) == .wait)
        #expect(MarkerMilestone.verdict("cycling_ftp", baseline: .init(date: ago(30), basis: estimate),
                                        then: .init(value: 250, basis: estimate),
                                        now: .init(value: 280, basis: .manual)) == .rebase)
    }

    /// An estimate switched on or off, another source, a corrected max HR: the value jumps
    /// without the athlete having changed.
    @Test func anotherBasisStartsOver() {
        func change(_ old: MarkerReading.Basis, _ new: MarkerReading.Basis) -> MarkerMilestone.Verdict {
            // Resolved today, the old day answers on the new basis too.
            MarkerMilestone.verdict("vo2max_running", baseline: .init(date: ago(30), basis: old),
                                    then: .init(value: 50, basis: new), now: .init(value: 55, basis: new))
        }
        #expect(change(.synced(rank: 2), estimate) == .rebase)
        #expect(change(estimate, .synced(rank: 2)) == .rebase)
        #expect(change(.synced(rank: 1), .synced(rank: 2)) == .rebase)
        #expect(change(.manual, estimate) == .rebase)
        #expect(change(estimate, .estimate(maxHR: 185)) == .rebase)
        // The baseline's day no longer has a value of its kind.
        #expect(MarkerMilestone.verdict("vo2max_running", baseline: .init(date: ago(30), basis: estimate),
                                        then: .init(value: 50, basis: .synced(rank: 2)),
                                        now: .init(value: 55, basis: estimate)) == .rebase)
    }

    @Test func anUnsettledEstimateWaitsAndIsNoBaseline() {
        let baseline = MarkerMilestone.Baseline(date: ago(30), basis: estimate)
        let settled = MarkerReading(value: 55, basis: estimate)
        let calibrating = MarkerReading(value: 50, basis: estimate, isSettled: false)
        #expect(MarkerMilestone.verdict("vo2max_running", baseline: baseline, then: settled, now: calibrating) == .wait)
        #expect(MarkerMilestone.verdict("vo2max_running", baseline: baseline, then: calibrating, now: settled) == .rebase)
        #expect(MarkerMilestone.verdict("vo2max_running", baseline: baseline, then: settled, now: nil) == .wait)
    }

    /// 250 W at 70 kg is 257 W at 72 kg on the same level: 250 × 72 / 70 = 257.1. A lighter
    /// athlete's watts are taken as they are.
    @Test func wattsGainedOnTheScaleDoNotCount() {
        #expect(verdict("cycling_ftp", from: 250, to: 257, massThen: 70, massNow: 72) == .wait)
        #expect(verdict("cycling_ftp", from: 250, to: 263, massThen: 70, massNow: 72) == .improved(from: 250, to: 263))
        #expect(verdict("cycling_ftp", from: 250, to: 255, massThen: 72, massNow: 70) == .improved(from: 250, to: 255))
    }

    // MARK: The workout behind it

    @Test func theLargestGainIsTheCause() {
        func move(_ id: String, _ before: Double?, _ after: Double) -> MarkerMove {
            .init(activityID: id, date: now, before: before, after: after)
        }
        let moves = [move("a", 50, 50.4), move("first", nil, 60), move("b", 50.4, 51.2), move("c", 51.2, 48)]
        #expect(MarkerMilestone.cause(moves)?.activityID == "b")
        #expect(MarkerMilestone.cause([move("c", 51.2, 48), move("first", nil, 60)]) == nil)
    }
}
