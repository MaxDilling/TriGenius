import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `PlanStreak`. Update alongside Analytics/PlanStreak.swift.

private let cal = Calendar.current
private let monday = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000))
/// Day `weekday` (0 = Monday) of the week `week` weeks from the running one.
private func day(_ week: Int, _ weekday: Int = 0) -> Date {
    cal.date(byAdding: .day, value: week * 7 + weekday, to: monday)!
}
private let wednesday = day(0, 2)

/// `points` done of `goal` in the week `week` weeks from the running one.
private typealias Week = (week: Int, points: Double, goal: Double)

private func streak(_ weeks: [Week], breaks: Set<Date> = [], ahead: Double = 0, isSynced: Bool = true,
                    today: Date = wednesday) -> PlanStreak {
    PlanStreak(goals: Dictionary(uniqueKeysWithValues: weeks.map { (day($0.week), $0.goal) }),
               done: Dictionary(uniqueKeysWithValues: weeks.map { (day($0.week), $0.points) }),
               breaks: breaks, ahead: ahead, isSynced: isSynced, today: today)
}

@Test func keptWeeksCountBackToTheLastMissedOne() {
    // 320 of 400 = 80 % is kept, 319 is not.
    let s = streak([(-5, 500, 500), (-4, 319, 400), (-3, 320, 400), (-2, 900, 400), (-1, 80, 100)])
    #expect(s.weeks.map(\.state) == [.kept, .missed, .kept, .kept, .kept, .paused])
    #expect(s.count == 3)
}

@Test func aMissedLastWeekStartsOver() {
    #expect(streak([(-2, 400, 400), (-1, 0, 400)]).count == 0)
}

// MARK: The running week

@Test func theRunningWeekIsNeverMissed() {
    for today in [day(0), wednesday, day(0, 6)] {
        let s = streak([(-1, 400, 400), (0, 0, 500)], today: today)
        #expect(s.current?.state == .open)
        #expect(s.count == 1)
    }
}

@Test func theRunningWeekCountsOnceEnoughIsDone() {
    #expect(streak([(-1, 400, 400), (0, 400, 500)]).count == 2)
    // More planned: 80 % of 600 is 480.
    let more = streak([(-1, 400, 400), (0, 400, 600)])
    #expect(more.count == 1)
    #expect(more.current?.needed == 480)
    #expect(more.current?.missing == 80)
}

@Test func whatIsMissingIsInReachWhileEnoughIsPlanned() {
    #expect(streak([(0, 100, 500)], ahead: 300).isInReach)
    #expect(!streak([(0, 100, 500)], ahead: 299).isInReach)
}

/// Sunday's session can still arrive on Monday.
@Test func theLastWeekWaitsForItsSync() {
    let weeks: [Week] = [(-2, 400, 400), (-1, 300, 400)]
    let waiting = streak(weeks, isSynced: false)
    #expect(waiting.weeks.map(\.state) == [.kept, .open, .paused])
    #expect(waiting.count == 1)
    #expect(streak(weeks).count == 0)
    // Only the last one waits.
    #expect(streak([(-3, 400, 400), (-2, 0, 400)], isSynced: false).count == 0)
}

// MARK: Weeks that pause

@Test func aWeekWithoutAGoalPauses() {
    let s = streak([(-3, 400, 400), (-1, 400, 400)])
    #expect(s.weeks.map(\.state) == [.kept, .paused, .kept, .paused])
    #expect(s.count == 2)
}

/// A week pinned to 0 neither ends the streak nor adds to it, whatever was done in it.
@Test func aBreakPauses() {
    #expect(streak([(-3, 400, 400), (-2, 0, 400), (-1, 400, 400)], breaks: [day(-2)]).count == 2)
    #expect(streak([(-3, 400, 400), (-2, 400, 400), (-1, 400, 400)], breaks: [day(-2)]).count == 2)
    #expect(streak([(0, 100, 500)], breaks: [day(0)]).current?.state == .paused)
}

/// Before the first week with a goal there is no history to judge.
@Test func theHistoryBeginsWithTheFirstGoal() {
    #expect(streak([]).weeks.map(\.state) == [.paused])
    #expect(streak([]).count == 0)
    #expect(streak([(-1, 200, 200)]).weeks.map(\.start) == [day(-1), day(0)])
    // Goals ahead of this week say nothing yet.
    #expect(streak([(1, 0, 400)]).weeks.count == 1)
}

/// Both clock changes, in a zone that has them: no week is lost or counted twice.
@Test func weeksSurviveTheClockChange() {
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
    berlin.firstWeekday = 2
    let first = berlin.date(from: DateComponents(year: 2026, month: 3, day: 2))!
    let points = Dictionary(uniqueKeysWithValues: (0..<40).map { (berlin.date(byAdding: .day, value: $0 * 7, to: first)!, 100.0) })
    let today = berlin.date(byAdding: .day, value: 40 * 7, to: first)!
    let s = PlanStreak(goals: points, done: points, breaks: [], ahead: 0, isSynced: true, today: today, calendar: berlin)
    #expect(s.count == 40)
    #expect(s.weeks.count == 41)
}

/// Three weeks kept with a break between them beat the two after the missed one.
@Test func theLongestRunOfASeason() {
    let s = streak([(-7, 200, 200), (-6, 0, 300), (-5, 200, 200), (-4, 200, 200), (-3, 0, 200), (-2, 200, 200), (-1, 200, 200)],
                   breaks: [day(-6)])
    #expect(s.count == 2)
    #expect(s.longest(in: Season(year: 2023, today: wednesday)) == 3)
    #expect(s.longest(in: Season(year: 2024, today: wednesday)) == 0)
}
