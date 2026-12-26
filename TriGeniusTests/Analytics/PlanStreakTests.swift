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

/// The first `done` of `planned` sessions of a week done, one a day from Monday.
private func week(_ week: Int, _ done: Int, of planned: Int) -> [PlanStreak.Session] {
    (0..<planned).compactMap { .init(day: day(week, $0), isDone: $0 < done) }
}
private func streak(_ sessions: [PlanStreak.Session], breaks: Set<Date> = [], isSynced: Bool = true,
                    today: Date = wednesday) -> PlanStreak {
    PlanStreak(sessions, breaks: breaks, isSynced: isSynced, today: today)
}

@Test func aWeekNeedsFourFifthsOfItsSessions() {
    #expect((0...10).map(PlanStreak.needed) == [0, 1, 2, 3, 4, 4, 5, 6, 7, 8, 8])
}

@Test func keptWeeksCountBackToTheLastMissedOne() {
    // 4 of 5 = 80 % is kept, 3 of 4 = 75 % is not.
    let s = streak(week(-5, 5, of: 5) + week(-4, 3, of: 4) + week(-3, 4, of: 5) + week(-2, 3, of: 3) + week(-1, 1, of: 1))
    #expect(s.weeks.map(\.state) == [.kept, .missed, .kept, .kept, .kept, .paused])
    #expect(s.count == 3)
}

@Test func aMissedLastWeekStartsOver() {
    #expect(streak(week(-2, 4, of: 4) + week(-1, 0, of: 4)).count == 0)
}

// MARK: The running week

@Test func theRunningWeekIsNeverMissed() {
    for today in [day(0), wednesday, day(0, 6)] {
        let s = streak(week(-1, 4, of: 4) + week(0, 0, of: 5), today: today)
        #expect(s.current?.state == .open)
        #expect(s.count == 1)
    }
}

@Test func theRunningWeekCountsOnceEnoughIsDone() {
    #expect(streak(week(-1, 4, of: 4) + week(0, 4, of: 5)).count == 2)
    // Another session planned: 4 of 6 needs one more.
    let more = streak(week(-1, 4, of: 4) + week(0, 4, of: 6))
    #expect(more.count == 1)
    #expect(more.current?.missing == 1)
}

/// 1 of 5 done needs 3 more: on Wednesday Wed, Thu and Fri are open, on Thursday two.
@Test func whatIsMissingIsInReachWhileEnoughSessionsAreAhead() {
    let sessions = week(0, 1, of: 5)
    #expect(streak(sessions, today: wednesday).current?.missing == 3)
    #expect(streak(sessions, today: wednesday).isInReach)
    #expect(!streak(sessions, today: day(0, 3)).isInReach)
}

/// Sunday's session can still arrive on Monday.
@Test func theLastWeekWaitsForItsSync() {
    let sessions = week(-2, 4, of: 4) + week(-1, 3, of: 4)
    let waiting = streak(sessions, isSynced: false)
    #expect(waiting.weeks.map(\.state) == [.kept, .open, .paused])
    #expect(waiting.count == 1)
    #expect(streak(sessions).count == 0)
    // Only the last one waits.
    #expect(streak(week(-3, 4, of: 4) + week(-2, 0, of: 4), isSynced: false).count == 0)
}

// MARK: Weeks that pause

@Test func aWeekWithoutPlannedSessionsPauses() {
    let s = streak(week(-3, 4, of: 4) + week(-1, 4, of: 4))
    #expect(s.weeks.map(\.state) == [.kept, .paused, .kept, .paused])
    #expect(s.count == 2)
}

/// A week pinned to 0 TSS neither ends the streak nor adds to it, whatever was done in it.
@Test func aBreakPauses() {
    #expect(streak(week(-3, 4, of: 4) + week(-2, 0, of: 4) + week(-1, 4, of: 4), breaks: [day(-2)]).count == 2)
    #expect(streak(week(-3, 4, of: 4) + week(-2, 4, of: 4) + week(-1, 4, of: 4), breaks: [day(-2)]).count == 2)
    #expect(streak(week(0, 1, of: 5), breaks: [day(0)]).current?.state == .paused)
}

/// Before the first planned week there is no history to judge.
@Test func theHistoryBeginsWithTheFirstPlannedWeek() {
    #expect(streak([]).weeks.map(\.state) == [.paused])
    #expect(streak([]).count == 0)
    #expect(streak(week(-1, 2, of: 2)).weeks.map(\.start) == [day(-1), day(0)])
    // Plans ahead of this week say nothing yet.
    #expect(streak(week(1, 0, of: 4)).weeks.count == 1)
}

// MARK: Which sessions count

@Test func aSuggestionCountsNeitherWay() {
    #expect(PlanStreak.Session(day: monday, isDone: false, isSuggestion: true) == nil)
    #expect(PlanStreak.Session(day: monday, isDone: true, isSuggestion: true) == nil)
}

@Test func aRaceCountsOnceItIsLinked() {
    #expect(PlanStreak.Session(day: monday, isDone: false, isRace: true) == nil)
    #expect(PlanStreak.Session(day: monday, isDone: true, isRace: true)?.isDone == true)
}

/// Both clock changes, in a zone that has them: no week is lost or counted twice.
@Test func weeksSurviveTheClockChange() {
    var berlin = Calendar(identifier: .gregorian)
    berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
    let first = berlin.date(from: DateComponents(year: 2026, month: 3, day: 2))!
    let sessions = (0..<40).compactMap { week in
        PlanStreak.Session(day: berlin.date(byAdding: .day, value: week * 7 + 6, to: first)!, isDone: true)
    }
    let today = berlin.date(byAdding: .day, value: 40 * 7, to: first)!
    let s = PlanStreak(sessions, breaks: [], isSynced: true, today: today, calendar: berlin)
    #expect(s.count == 40)
    #expect(s.weeks.count == 41)
}

/// Three weeks kept with a break between them beat the two after the missed one.
@Test func theLongestRunOfASeason() {
    let s = streak(week(-7, 2, of: 2) + week(-6, 0, of: 3) + week(-5, 2, of: 2) + week(-4, 2, of: 2) + week(-3, 0, of: 2)
                   + week(-2, 2, of: 2) + week(-1, 2, of: 2), breaks: [day(-6)])
    #expect(s.count == 2)
    #expect(s.longest(in: Season(year: 2023, today: wednesday)) == 3)
    #expect(s.longest(in: Season(year: 2024, today: wednesday)) == 0)
}
