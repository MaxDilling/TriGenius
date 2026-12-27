import Foundation
import Testing
@testable import TriGenius

// Pins which sentence the running week gets. Update alongside Analytics/ThisWeek.swift.

private let monday = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000))
private func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: monday)! }
private let swim = ThisWeek.Session(date: day(6), name: "Swim")
private let run = ThisWeek.Session(date: day(3), name: "Run")

/// The running week, today Wednesday, with `done` of `goal` points and `ahead` still planned.
private func message(_ done: Double, of goal: Double, ahead: Double = 0, isBreak: Bool = false,
                     open: [ThisWeek.Session] = [], unplanned: [SportFamily] = []) -> ThisWeek.Message {
    let streak = PlanStreak(goals: [monday: goal], done: [monday: done], breaks: isBreak ? [monday] : [], ahead: ahead,
                            isSynced: true, today: day(2))
    return ThisWeek.message(week: streak.current, isInReach: streak.isInReach, open: open, unplanned: unplanned)
}

@Test func thisWeek_aBreakAsksForNothing() {
    #expect(message(0, of: 0, isBreak: true, unplanned: [.swim]) == .rest)
    #expect(message(500, of: 400, isBreak: true, open: [swim]) == .rest)
}

/// Done from 80 % on, exactly when the streak counts the week, whatever a single sport lacks.
@Test func thisWeek_isDoneWhenItCounts() {
    #expect(message(320, of: 400, unplanned: [.swim]) == .done(next: nil))
    #expect(message(319, of: 400) == .short)
    #expect(message(400, of: 400, ahead: 50, open: [swim]) == .done(next: swim))
}

@Test func thisWeek_aSportWithNothingPlannedComesBeforeWhatIsPlanned() {
    #expect(message(100, of: 400, ahead: 300, open: [run, swim], unplanned: [.bike]) == .unplanned([.bike]))
    #expect(message(0, of: 0, unplanned: [.run]) == .unplanned([.run]))
}

@Test func thisWeek_countsWhatIsToGoOnlyWhileItIsEnough() {
    // 80 % of 400 is 320: 220 more than the 100 done.
    #expect(message(100, of: 400, ahead: 220, open: [run, swim]) == .toGo(2, next: run))
    #expect(message(100, of: 400, ahead: 219, open: [run, swim]) == .short)
    // Planned sessions without a goal to measure them by.
    #expect(message(0, of: 0, open: [swim]) == .toGo(1, next: swim))
    #expect(message(80, of: 0) == .empty)
}

@Test @MainActor func thisWeek_unplannedIsASportWithAGoalAndNothingInIt() {
    let goal = WeeklyTarget(durationMinutes: 60, tss: 100)
    let week = WeekTargets(weekStart: monday, targets: [.swim: goal, .bike: goal, .run: WeeklyTarget(durationMinutes: 0, tss: 0), .strength: goal],
                           projections: [.bike: WeeklyProjection(projectedTSS: 40)], visibleFamilies: [.swim, .bike, .run, .strength])
    // Bike has a plan, run no goal.
    #expect(ThisWeek.unplanned(week, slots: [.strength]) == [.swim, .strength])
    // No free day left for one of them.
    #expect(ThisWeek.unplanned(week, slots: [.bike]) == [])
}

@Test func thisWeek_pastSessions() {
    func state(_ offset: Int, isSuggestion: Bool = false, isRace: Bool = false) -> ThisWeek.State? {
        ThisWeek.state(ofOpen: day(offset), isSuggestion: isSuggestion, isRace: isRace, today: day(2).addingTimeInterval(3600 * 20))
    }
    #expect(state(1) == .missed)
    #expect(state(2) == .open)
    #expect(state(1, isSuggestion: true) == nil)
    #expect(state(3, isSuggestion: true) == .open)
    #expect(state(1, isRace: true) == .open)
}

@Test func thisWeek_wording() {
    func text(_ message: ThisWeek.Message) -> String { message.text(today: day(2)) }
    let sunday = day(6).formatted(.dateTime.weekday(.wide))
    #expect(text(.toGo(1, next: swim)) == "1 to go: Swim on \(sunday)")
    #expect(text(.toGo(3, next: run)) == "3 to go, next: Run tomorrow")
    #expect(text(.done(next: .init(date: day(2), name: "Bike and Run"))) == "Week done, still planned: Bike and Run today")
    #expect(text(.unplanned([.swim])) == "Nothing planned for Swim yet")
}
