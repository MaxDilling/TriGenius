import Testing
import Foundation
@testable import TriGenius

// Pins the injury-relevant load summary against a hand-built history. "Today" is
// Thursday 2026-06-11 at noon; its week starts Monday 06-08.

private func day(_ ymd: String) -> Date { DateFormatter.ymd.date(from: ymd)! }
private let today = Calendar.current.date(byAdding: .hour, value: 12, to: day("2026-06-11"))!

@MainActor
private func run(_ ymd: String, km: Double, tss: Double) -> WorkoutRecord {
    WorkoutRecord(id: "test:\(ymd)", source: "test", date: day(ymd), sport: "running", name: ymd,
                  isCompleted: true, durationMinutes: km * 6, distanceKm: km, tss: tss)
}

@MainActor
private func history() -> [WorkoutRecord] {
    [run("2026-05-19", km: 8, tss: 40), run("2026-05-26", km: 8, tss: 40),
     run("2026-06-02", km: 8, tss: 40), run("2026-06-09", km: 10, tss: 55)]
}

@MainActor
@Test func trainingLoad_rampAndLongestSession() {
    let summary = TrainingLoadAnalytics.summary(records: history(), snapshot: nil, today: today)
    let runs = summary.perSport.first { $0.family == .run }!
    #expect(runs.currentWeekDistanceKm == 10)
    // The three completed weeks before this one hold 8 km each: 10 / 8 − 1.
    #expect(runs.baselineWeeklyDistanceKm == 8)
    #expect(abs(runs.rampRate! - 0.25) < 1e-9)
    #expect(runs.recentLongest?.distanceKm == 10)
    #expect(runs.baselineLongest?.distanceKm == 8)
    #expect(abs(runs.longestProgressionRatio! - 1.25) < 1e-9)
    #expect(runs.longSessionShare == 1)
    // 0 + 1 + 1 + 1 sessions over the four completed weeks.
    #expect(runs.avgSessionsPerWeek == 0.75)
}

@MainActor
@Test func trainingLoad_noBaselineMeansNoRamp() {
    let summary = TrainingLoadAnalytics.summary(records: [run("2026-06-09", km: 10, tss: 55)],
                                                snapshot: nil, today: today)
    let runs = summary.perSport.first { $0.family == .run }!
    #expect(runs.rampRate == nil)
    #expect(runs.longestProgressionRatio == nil)
    #expect(summary.load == nil)
}

@MainActor
@Test func trainingLoad_strengthOnlyWhenDone() {
    let summary = TrainingLoadAnalytics.summary(records: history(), snapshot: nil, today: today)
    #expect(!summary.perSport.contains { $0.family == .strength })
}

@MainActor
@Test func trainingLoad_weeksKeepTSSAndPointsApart() {
    // Tuesday: a gym session with 3 recorded sets, 9 points in place of its 20 TSS.
    let gym = WorkoutRecord(id: "test:gym", source: "test", date: day("2026-06-09"), sport: "strength_training", name: "Gym",
                            isCompleted: true, durationMinutes: 30, tss: 20,
                            detailsJSON: #"{"strength":{"exercises":[{"exercise_id":"back_squat","sets":[{"reps":5},{"reps":5},{"reps":5}]}]}}"#)
    let summary = TrainingLoadAnalytics.summary(records: history() + [gym],
                                                snapshot: PMCPoint(date: today, ctl: 40, atl: 45, tsb: -5), today: today)
    #expect(summary.load?.currentWeek == TrainingLoad(tss: 55, strengthPoints: 9))
    #expect(summary.load?.priorWeek == TrainingLoad(tss: 40))
}
