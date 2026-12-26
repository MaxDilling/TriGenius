import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `SeasonProgress`. Update alongside Analytics/SeasonProgress.swift.

private let cal = Calendar.current
private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day))!
}
private let today = date(2026, 3, 31).addingTimeInterval(15 * 3600)
private let running = Season(year: 2026, today: today)

@MainActor
private func workout(_ day: Date, _ sport: String = "running", minutes: Double = 60, km: Double = 10) -> ActivityListItem {
    ActivityListItem(WorkoutRecord(id: UUID().uuidString, source: "garmin", date: day, sport: sport, name: "Session",
                                   durationMinutes: minutes, distanceKm: km, tss: 50), strengthSets: nil)
}

// MARK: Season

@Test func theRunningSeasonEndsWithTodayAndComparesTheSameDays() {
    #expect(running.start == date(2026, 1, 1))
    #expect(running.end == date(2026, 4, 1))
    #expect(running.previous().start == date(2025, 1, 1))
    #expect(running.previous().end == date(2025, 4, 1))
    #expect(Season(year: 2025, today: today).end == date(2026, 1, 1))
}

@Test func aSeasonIsCoveredFromItsFirstWeek() {
    #expect(running.isCovered(from: date(2025, 6, 1)))
    #expect(running.isCovered(from: date(2026, 1, 7)))
    #expect(!running.isCovered(from: date(2026, 1, 9)))
    #expect(!running.isCovered(from: nil))
}

@Test func theSeasonsReachBackToTheFirstWorkout() {
    #expect(Season.all(firstWorkout: date(2024, 5, 1), today: today).map(\.year) == [2026, 2025, 2024])
    #expect(Season.all(firstWorkout: date(2015, 5, 1), today: today).map(\.year) == [2026, 2025, 2024, 2023, 2022])
    #expect(Season.all(firstWorkout: nil, today: today).map(\.year) == [2026])
}

// MARK: Volume

/// 90 days from January 1 to March 31: 180 min over 90/7 weeks are 14 min a week.
@Test @MainActor func aSeasonAddsUpItsWorkouts() throws {
    let items = [workout(date(2026, 1, 2)), workout(date(2026, 1, 6), "cycling", minutes: 90, km: 40),
                 workout(date(2026, 1, 7), minutes: 30, km: 5), workout(date(2025, 12, 31))]
    let volume = SeasonVolume(items, season: running, firstWorkout: date(2025, 12, 31))
    #expect(volume.minutes == 180)
    #expect(volume.workouts == 3)
    #expect(volume.sports.map(\.family) == [.bike, .run])
    #expect(volume.sports.map(\.distanceKm) == [40, 15])
    #expect(volume.hours.count == 90)
    #expect(volume.hours[0].hours == 0)
    #expect(volume.hours[5] == .init(date: date(2026, 1, 6), hours: 2.5))
    #expect(volume.hours.last == .init(date: date(2026, 3, 31), hours: 3))
    #expect(abs(volume.weeklyMinutes - 14) < 1e-9)
    let week = try #require(volume.biggestWeek)
    #expect(week.start == TrainingVolume.weekStart(of: date(2026, 1, 6)))
    #expect(week.minutes == 120)
}

/// Data from March 18 on: 14 days, two weeks.
@Test @MainActor func theAverageWeekStartsWithTheHistory() {
    let first = date(2026, 3, 18)
    #expect(SeasonVolume([workout(first, minutes: 200)], season: running, firstWorkout: first).weeklyMinutes == 100)
}

@Test @MainActor func aSeasonComparesWithTheSameDaysOnly() throws {
    let items = [workout(date(2026, 2, 1)), workout(date(2025, 2, 1), minutes: 45), workout(date(2025, 4, 1), minutes: 500)]
    let comparison = SeasonComparison(items, season: running, firstWorkout: date(2024, 12, 1), today: today)
    #expect(try #require(comparison.previous).minutes == 45)
    #expect(comparison.previousHours.count == 365)
    #expect(comparison.previousHours.first?.date == date(2026, 1, 1))
    #expect(comparison.previousHours.last?.hours == 545.0 / 60)
}

@Test @MainActor func aYearTheHistoryOnlyHalfCoversIsNoComparison() {
    let first = date(2025, 2, 1)
    let comparison = SeasonComparison([workout(date(2026, 2, 1)), workout(first)], season: running,
                                      firstWorkout: first, today: today)
    #expect(comparison.previous == nil)
    #expect(comparison.previousHours.isEmpty)
}

// MARK: Markers

private let estimate = MarkerReading.Basis.estimate(maxHR: 190)

private func marker(_ key: String, _ from: Double, _ to: Double, massThen: Double? = nil, massNow: Double? = nil) -> SeasonMarker? {
    SeasonMarker(key, now: .init(value: to, basis: estimate, massKg: massNow), days: [running.start]) { _ in
        .init(value: from, basis: estimate, massKg: massThen)
    }
}

@Test func aMarkerMovesByItsMilestoneStep() {
    #expect(marker("cycling_ftp", 250, 255)?.outcome == .improved)
    #expect(marker("cycling_ftp", 250, 254)?.outcome == .steady)
    #expect(marker("cycling_ftp", 250, 246)?.outcome == .steady)
    #expect(marker("cycling_ftp", 250, 245)?.outcome == .declined)
    // 4:50 to 4:56 /km is slower.
    #expect(marker("lactate_threshold_speed", 1000.0 / 290, 1000.0 / 296)?.outcome == .declined)
    #expect(marker("weight_kg", 70, 60) == nil)
}

/// 250 W at 70 kg and 260 W at 73 kg are the same watts per kilogram; 240 W at 67 kg too.
@Test func theScaleAloneMovesNoMarker() {
    #expect(marker("cycling_ftp", 250, 260, massThen: 70, massNow: 73)?.outcome == .steady)
    #expect(marker("cycling_ftp", 250, 240, massThen: 70, massNow: 67)?.outcome == .steady)
    #expect(marker("cycling_ftp", 250, 280, massThen: 70, massNow: 73)?.outcome == .improved)
    #expect(marker("cycling_ftp", 250, 220, massThen: 70, massNow: 67)?.outcome == .declined)
}

@Test func theBaselineIsTheFirstReadingThatCompares() throws {
    let days = SeasonMarker.baselineDays(running)
    #expect(days == [date(2026, 1, 1), date(2026, 2, 1), date(2026, 3, 1)])
    let story = try #require(SeasonMarker("cycling_ftp", now: .init(value: 260, basis: estimate), days: days) { day in
        switch day {
        case days[0]: .init(value: 200, basis: .synced(rank: 2))
        case days[1]: .init(value: 210, basis: estimate, isSettled: false)
        default: .init(value: 250, basis: estimate)
        }
    })
    #expect(story.from == 250)
    #expect(story.since == days[2])
    #expect(story.outcome == .improved)
}

@Test func nothingComparableIsSaid() {
    let now = MarkerReading(value: 260, basis: estimate)
    #expect(SeasonMarker("cycling_ftp", now: now, days: [running.start]) { _ in nil }?.outcome == .unknown)
    let loose = MarkerReading(value: 260, basis: estimate, isSettled: false)
    #expect(SeasonMarker("cycling_ftp", now: loose, days: [running.start]) { _ in now }?.outcome == .unsettled)
    // Four weeks into January at the earliest.
    #expect(SeasonMarker.baselineDays(Season(year: 2026, today: date(2026, 1, 27))).isEmpty)
    #expect(SeasonMarker.baselineDays(Season(year: 2026, today: date(2026, 1, 28))).count == 1)
}

// MARK: Signals

/// Alternating around `level(day)` by ±1 on every day of the season from `first` on.
private func signal(from first: Int = 0, _ level: (Int) -> Double) -> [MetricPoint] {
    (first..<90).map { MetricPoint(date: cal.date(byAdding: .day, value: $0, to: running.start)!, value: level($0) + ($0.isMultiple(of: 2) ? 1 : -1)) }
}

@Test func aSignalComparesFourWeeksWithFourWeeks() throws {
    let rise = try #require(SeasonSignal("resting_hr", points: signal { $0 < 28 ? 48 : $0 < 62 ? 100 : 50 }, season: running, minChange: 0.5))
    #expect(rise.change.before == 48)
    #expect(rise.change.recent == 50)
    #expect(rise.isReal)
    let flat = try #require(SeasonSignal("resting_hr", points: signal { $0 < 28 ? 48 : 48.4 }, season: running, minChange: 0.5))
    #expect(!flat.isReal)
}

@Test func aSignalNeedsTwoSeparateStretches() {
    #expect(SeasonSignal("resting_hr", points: signal(from: 34) { _ in 48 }, season: running, minChange: 0.5)?.since == cal.date(byAdding: .day, value: 34, to: running.start))
    #expect(SeasonSignal("resting_hr", points: signal(from: 35) { _ in 48 }, season: running, minChange: 0.5) == nil)
    #expect(SeasonSignal("resting_hr", points: signal { _ in 48 }.filter { $0.date < date(2026, 3, 10) }, season: running, minChange: 0.5) == nil)
}
