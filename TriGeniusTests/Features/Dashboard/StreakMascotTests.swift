import Foundation
import Testing
@testable import TriGenius

// Which mood the running week gives the mascot; no state of it is a sad one.

private let monday = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000))

/// The running week seen on `weekday` (0 = Monday), the first `done` of `planned` sessions
/// done, one a day from Monday.
@MainActor private func mood(_ done: Int, of planned: Int, on weekday: Int = 0, isBreak: Bool = false) -> StreakMascot.Mood {
    func day(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: n, to: monday)! }
    let sessions = (0..<planned).compactMap { PlanStreak.Session(day: day($0), isDone: $0 < done) }
    return PlanStreak(sessions, breaks: isBreak ? [monday] : [], isSynced: true, today: day(weekday)).mood
}

@Test @MainActor func theMascotsMoodFollowsTheRunningWeek() {
    #expect(mood(1, of: 3, on: 1) == .ready)
    #expect(mood(3, of: 3, on: 2) == .proud)
    #expect(mood(1, of: 3, isBreak: true) == .resting)
    #expect(mood(0, of: 0) == .waiting)
    // Out of reach: all 3 are needed, and none is ahead on Sunday.
    #expect(mood(1, of: 3, on: 6) == .waiting)
}

/// A blend pairs the knots: with fewer on one side the rest of the line would be missing.
@Test(arguments: [(SquirrelPose.carrying, SquirrelPose.placing), (.ready, .finish)])
func blendedPosesHaveTheSameKnots(_ a: SquirrelPose, _ b: SquirrelPose) {
    func knots(_ pose: SquirrelPose) -> [Int] {
        [pose.tail, pose.torso, pose.nearLeg.leg, pose.nearLeg.foot, pose.farLeg.leg, pose.farLeg.foot, pose.nearArm.line, pose.farArm.line].map(\.count)
    }
    #expect(knots(a) == knots(b))
}
