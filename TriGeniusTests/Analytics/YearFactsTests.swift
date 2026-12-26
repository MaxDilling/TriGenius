import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `YearFacts`. Update alongside Analytics/YearFacts.swift.

private let cal = Calendar.current
private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}
private let today = date(2026, 3, 31, 15)
private let season = Season(year: 2026, today: today)

@MainActor
private func workout(_ start: Date, _ sport: String = "running", minutes: Double = 60, km: Double = 10, name: String = "Session") -> ActivityListItem {
    ActivityListItem(WorkoutRecord(id: UUID().uuidString, source: "garmin", date: start, sport: sport, name: name,
                                   durationMinutes: minutes, distanceKm: km), strengthSets: nil)
}

private func stored(_ start: Date, _ family: SportFamily = .run, minutes: Double = 60, details: String) -> SeasonWorkout {
    SeasonWorkout(start: start, family: family, provider: "garmin", minutes: minutes, detailsJSON: details, segmentsJSON: "",
                  zoneHistogramData: Data(), hasEnteredTSS: false)
}

// MARK: When

/// Seven Mondays at 18:05, five Tuesdays at 7:30. The ride at 1:15 belongs to the night before, and
/// the one at midnight has no time of day.
@Test func theClockCountsTheHoursWorkoutsBeganAt() throws {
    let evenings = (0..<7).map { date(2026, 1, 5 + 7 * $0, 18, 5) }, mornings = (0..<5).map { date(2026, 1, 6 + 7 * $0, 7, 30) }
    let clock = try #require(YearClock(evenings + mornings + [date(2026, 2, 21, 1, 15), date(2026, 2, 22)]))
    #expect(clock.count == 13)
    #expect(clock.hour == 18)
    #expect(clock.hours[18] == 7)
    #expect(clock.hours[7] == 5)
    #expect(clock.weekday == 2)
    #expect(clock.onWeekday == 7)
    #expect(clock.earliest == mornings[0])
    #expect(clock.latest == date(2026, 2, 21, 1, 15))
    #expect(YearClock(evenings + mornings.prefix(4)) == nil)
}

/// Nine hours on nine days in the week from January 5 to 11 and three single ones later: 12 h over
/// 90 days are 56 minutes a week.
@Test @MainActor func theBiggestWeekStandsOutFromTheAverage() throws {
    let days = [5, 5, 6, 7, 8, 9, 10, 11, 11]
    let items = days.map { workout(date(2026, 1, $0, 9)) } + [2, 9, 16].map { workout(date(2026, 3, $0, 9)) }
    let volume = SeasonComparison(items, season: season, firstWorkout: items[0].start, today: today).volume
    let week = try #require(YearWeek(items, volume: volume))
    #expect(week.minutes == 540)
    #expect(week.workouts == 9)
    #expect(week.average == volume.weeklyMinutes)
    #expect(week.days.map { $0.reduce(0) { $0 + $1.minutes } } == [120, 60, 60, 60, 60, 60, 120])
    #expect(week.fullestDay == 0)
}

@Test func daysInARowAndTheWayBack() {
    // Two days, 21 without, then six in a row, a day off and one more.
    let back = YearDays([1, 1] + Array(repeating: 0, count: 21) + [1, 2, 1, 1, 1, 1, 0, 1])
    #expect(back.row == 23..<29)
    #expect(back.gap == 2..<23)
    #expect(back.workoutsSince == 8)
    // A day less is no long break, and neither is one with only four workouts since.
    #expect(YearDays([1] + Array(repeating: 0, count: 20) + [1, 1, 1, 1, 1]).gap == nil)
    #expect(YearDays([1] + Array(repeating: 0, count: 30) + [1, 1, 1, 1]).gap == nil)
    #expect(YearDays([0, 0]).row.isEmpty)
}

// MARK: Never before

/// The run goes from 20 to 25 km, by a quarter; the ride from 100 to 110, by a tenth.
@Test @MainActor func theRecordIsTheLargestGain() throws {
    let runs = (1...5).map { workout(date(2024, 5, $0), km: Double($0) * 4) }, rides = (1...5).map { workout(date(2025, 6, $0), "cycling", km: Double($0) * 20) }
    let now = [workout(date(2026, 2, 1), km: 25, name: "Long one"), workout(date(2026, 2, 2), "cycling", km: 110)]
    let record = try #require(YearRecord(runs + rides + now, season: season))
    #expect(record == YearRecord(family: .run, name: "Long one", day: date(2026, 2, 1), km: 25, before: 20, since: 2024))
    #expect(YearRecord(runs.dropLast() + now, season: season) == nil)
    // 20.5 of 20 km may be the recording.
    #expect(YearRecord(runs + [workout(date(2026, 2, 1), km: 20.5)], season: season) == nil)
}

@Test @MainActor func aNewSportHadNextToNothingTheYearBefore() {
    let swims = (1...10).map { workout(date(2026, 2, $0), "lap_swimming", km: 0.2 * Double($0)) }, one = workout(date(2025, 7, 1), "lap_swimming", km: 1)
    func newcomer(_ items: [ActivityListItem], since: Date) -> YearNewcomer? { YearNewcomer(items, season: season, firstWorkout: since, today: today) }
    #expect(newcomer(swims + [one], since: date(2024, 6, 1)) == YearNewcomer(family: .swim, sessions: 10, before: 1, first: date(2026, 2, 1), furthestKm: 2))
    #expect(newcomer(swims + [one, one], since: date(2024, 6, 1)) == nil)
    #expect(newcomer(Array(swims.dropLast()), since: date(2024, 6, 1)) == nil)
    // Nobody knows what was before the records.
    #expect(newcomer(swims, since: date(2025, 6, 1)) == nil)
}

// MARK: Added up

@Test func climbingAddsUpWhereTheDistanceHasIt() throws {
    let hills = [stored(date(2026, 1, 1, 9), details: #"{"distance_km":45,"elevation_gain_m":700}"#), stored(date(2026, 1, 3, 9), details: #"{"distance_km":45,"elevation_gain_m":500}"#)]
    let swim = stored(date(2026, 1, 2, 9), .swim, details: #"{"distance_km":30}"#)
    let climb = try #require(YearTotals(hills + [swim, stored(date(2026, 1, 4), details: #"{"distance_km":10}"#)], season: season).climb)
    #expect(climb.meters == 1200)
    #expect(climb.days.count == 90)
    #expect(Array(climb.days.prefix(4)) == [700, 700, 1200, 1200])
    // 90 of 101 km are less than nine tenths.
    #expect(YearTotals(hills + [stored(date(2026, 1, 4), details: #"{"distance_km":11}"#)], season: season).climb == nil)
}

/// Ten hours at 140 are 84,000 beats.
@Test func heartbeatsNeedHalfTheTimeRecorded() throws {
    let with = (1...10).map { stored(date(2026, 1, $0), details: #"{"avg_hr":140}"#) }
    let heart = try #require(YearTotals(with + [stored(date(2026, 2, 1), minutes: 600, details: "{}")], season: season).heart)
    #expect(heart == YearHeart(beats: 84_000, minutes: 600, counted: 10, workouts: 11))
    #expect(heart.perMinute == 140)
    #expect(YearTotals(with + [stored(date(2026, 2, 1), minutes: 601, details: "{}")], season: season).heart == nil)
    #expect(YearTotals(Array(with.dropLast()), season: season).heart == nil)
}

/// Five sessions of 8 × 50 and 5 × 60 kg are 3,500 kg; body weight and assistance count for nothing.
@Test func theLiftIsRepsTimesWeight() throws {
    let session = [StrengthSets.SetRow(reps: 8, weightKg: 50), .init(reps: 5, weightKg: 60), .init(reps: 12), .init(reps: 6, weightKg: -20), .init(seconds: 45, weightKg: 10)]
    let bare = [StrengthSets.SetRow(reps: 12)]
    let lift = try #require(YearLift(Array(repeating: session, count: 5) + [bare]))
    #expect(lift.kg == 3500)
    #expect(lift.sets == 10)
    #expect(lift.counted == 5)
    #expect(lift.sessions == 6)
    #expect(YearLift(Array(repeating: session, count: 5) + Array(repeating: bare, count: 6)) == nil)
    #expect(YearLift(Array(repeating: session, count: 4)) == nil)
}

// MARK: Set against something

/// 3,440 km are more than 1 % short of the Moon, 3,466 are not.
@Test(arguments: [(41.0, nil), (42.0, 42.195), (3440, 2850), (3466, 3475), (50_000, 40_075)] as [(Double, Double?)])
func theLandmarkIsTheLargestReachedOrOneJustAhead(_ km: Double, _ size: Double?) {
    #expect(YearLandmark.matching(km, in: YearLandmark.distances)?.size == size)
}

// MARK: What kind of year

/// Fourteen hours: ten workouts of 24 minutes and two of 5 hours, all on weekdays, all running.
@Test @MainActor func traitsAreSortedByHowFarTheyAreOverTheirMark() {
    let short = (0..<10).map { workout(date(2026, 1, 5 + 7 * $0, 7), minutes: 24) }, long = [6, 13].map { workout(date(2026, 1, $0, 7), minutes: 300) }
    let items = short + long, volume = SeasonComparison(items, season: season, firstWorkout: items[0].start, today: today).volume
    let traits = YearTrait.all(items, volume: volume, clock: YearClock(items.map(\.start)), days: 90)
    // 1 of 0.4, 0.714 of 0.4, 0.833 of 0.5 and 1 of 0.8.
    #expect(traits.filter(\.isTitle).map(\.kind) == [.early, .longHaul, .shortHaul, .purist])
    #expect(traits.first { $0.kind == .purist }?.family == .run)
    #expect(traits.first { $0.kind == .weekend }?.share == 0)
    #expect(YearTrait.all(Array(items.dropLast()), volume: volume, clock: nil, days: 90).isEmpty)
}
