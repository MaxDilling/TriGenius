import Foundation
import Testing
@testable import TriGenius

// Which mood the running week gives the mascot: sad only once the weekend has come.

private let monday = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000))

/// The running week with `done` of its `goal` points done and `ahead` still planned.
@MainActor private func mood(_ done: Double, of goal: Double, ahead: Double = 0, isBreak: Bool = false, day: Int = 0) -> StreakMascot.Mood {
    let today = Calendar.current.date(byAdding: .day, value: day, to: monday)!
    return PlanStreak(goals: [monday: goal], done: [monday: done], breaks: isBreak ? [monday] : [], ahead: ahead,
               isSynced: true, today: today).mood(today: today)
}

@Test @MainActor func theMascotsMoodFollowsTheRunningWeek() {
    #expect(mood(100, of: 300, ahead: 200) == .ready)
    #expect(mood(240, of: 300) == .proud)
    #expect(mood(100, of: 300, ahead: 200, isBreak: true) == .resting)
    #expect(mood(0, of: 0) == .waiting)
    // Out of reach: 140 are missing, 100 are planned.
    #expect(mood(100, of: 300, ahead: 100) == .waiting)
    #expect(mood(100, of: 300, ahead: 100, day: 4) == .waiting)
    #expect(mood(100, of: 300, ahead: 100, day: 5) == .sad)
    #expect(mood(100, of: 300, ahead: 200, day: 6) == .ready)
    #expect(mood(0, of: 0, day: 6) == .waiting)
}

/// A blend pairs the knots: with fewer on one side the rest of the line would be missing.
@Test(arguments: [(SquirrelPose.carrying, SquirrelPose.placing), (.running, .finish)])
func blendedPosesHaveTheSameKnots(_ a: SquirrelPose, _ b: SquirrelPose) {
    func knots(_ pose: SquirrelPose) -> [Int] {
        [pose.tail, pose.body, pose.backLeg.line, pose.frontLeg.line, pose.backArm, pose.frontArm].map(\.count)
    }
    #expect(knots(a) == knots(b))
}
