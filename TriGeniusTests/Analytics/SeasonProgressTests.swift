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
    #expect(volume.days.count == 90)
    #expect(volume.days[0].hours == 0)
    #expect(volume.days[5] == .init(date: date(2026, 1, 6), hours: 2.5, points: 100))
    #expect(volume.days.last == .init(date: date(2026, 3, 31), hours: 3, points: 150))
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
    #expect(comparison.previousDays.count == 365)
    #expect(comparison.previousDays.first?.date == date(2026, 1, 1))
    #expect(comparison.previousDays.last?.hours == 545.0 / 60)
    #expect(comparison.previousDays.last?.points == 100)
    #expect(comparison.hasComparableLoad)
}

@Test @MainActor func aYearTheHistoryOnlyHalfCoversIsNoComparison() {
    let first = date(2025, 2, 1)
    let comparison = SeasonComparison([workout(date(2026, 2, 1)), workout(first)], season: running,
                                      firstWorkout: first, today: today)
    #expect(comparison.previous == nil)
    #expect(comparison.previousDays.isEmpty)
    #expect(!comparison.hasComparableLoad)
}

// MARK: Load

@Test @MainActor func aSeasonsLoadHoldsEverySport() {
    let strength = ActivityListItem(WorkoutRecord(id: "s", source: "garmin", date: date(2026, 1, 3), sport: "strength_training",
                                                  name: "Gym", durationMinutes: 60, tss: 30), strengthSets: [])
    let unscored = ActivityListItem(WorkoutRecord(id: "u", source: "garmin", date: date(2026, 1, 4), sport: "walking",
                                                  name: "Walk", durationMinutes: 40), strengthSets: nil)
    let volume = SeasonVolume([workout(date(2026, 1, 2)), workout(date(2026, 1, 5)), strength, unscored],
                              season: running, firstWorkout: date(2025, 12, 31))
    #expect(volume.load.points == 130)
    #expect(volume.days.last?.points == 130)
    // 180 of 220 minutes.
    #expect(abs(volume.load.coverage - 180.0 / 220) < 1e-9)
    #expect(volume.hasStrengthLoad)
    #expect(volume.sports.first { $0.family == .strength }?.load == TrainingLoad(strengthTSS: 30))
}

private func stored(_ day: Date, _ details: [String: Any], segments: [WorkoutSegment] = [], histogram: Data = Data(),
                    entered: Bool = false) -> SeasonWorkout {
    SeasonWorkout(start: day, family: SportFamily(sportKey: details["sport"] as? String ?? ""),
                  provider: "garmin", minutes: Coerce.double(details["duration_minutes"]) ?? 0, detailsJSON: String(compactJSON: details),
                  segmentsJSON: segments.isEmpty ? "" : WorkoutSegments.encode(segments), zoneHistogramData: histogram,
                  hasEnteredTSS: entered)
}

private func ride(_ watts: Int) -> [String: Any] {
    ["sport": "cycling", "duration_minutes": 60, "cycling": ["normalized_power_w": watts]]
}

private let now = {
    var snapshot = PerformanceSnapshot()
    snapshot.cyclingFTP = 250
    snapshot.lactateThrHR = 160
    return snapshot
}()

@Test func bothSeasonsAreScoredWithOneThreshold() {
    // An hour at 200 W is (200 / 250)² = 64 TSS in either year.
    let rescore = SeasonRescore([stored(date(2026, 2, 1), ride(250)), stored(date(2025, 2, 1), ride(200)),
                                 stored(date(2025, 2, 2), ride(200), entered: true), stored(date(2025, 5, 1), ride(200))],
                                season: running, snapshot: now)
    #expect(rescore.load == SeasonLoad([(60, 100)]))
    #expect(rescore.previous.points == 64)
    #expect(rescore.previous.coverage == 0.5)
}

/// Twelve hard sets are 36 points whatever the thresholds.
@Test func strengthPointsStayAsTheyAre() {
    var gym = stored(date(2026, 2, 1), ["sport": "strength_training", "duration_minutes": 60])
    gym.strengthPoints = 36
    #expect(SeasonRescore([gym, stored(date(2026, 2, 2), ride(250))], season: running, snapshot: now).load == SeasonLoad([(120, 136)]))
}

@Test func onlyWhatReadsTodaysThresholdsIsRescored() {
    let day = date(2026, 2, 1)
    #expect(TSSScoring.rescored(stored(day, ride(200)), snapshot: now) == 64)
    #expect(TSSScoring.rescored(stored(day, ride(200), entered: true), snapshot: now) == nil)
    // An hour at threshold heart rate, 100 TSS × 0.769, from the histogram. The zone seconds
    // alone were bucketed against the threshold of the day.
    let walk: [String: Any] = ["sport": "hiking", "duration_minutes": 60, "hr_zones_seconds": ["z2": 3600],
                               "hr_zones_bounds": [130, 143, 151, 163]]
    let histogram = ZoneHistogram.encode([.heartRate: [(value: 160, seconds: 3600)]])
    #expect(TSSScoring.rescored(stored(day, walk, histogram: histogram), snapshot: now) == 77)
    #expect(TSSScoring.rescored(stored(day, walk), snapshot: now) == nil)
    // A swim without CSS gets the typical intensity, whatever the athlete can do.
    let swim: [String: Any] = ["sport": "lap_swimming", "duration_minutes": 60, "distance_km": 2]
    #expect(TSSScoring.rescored(stored(day, swim), snapshot: now) == nil)
    var css = now
    css.cssPaceSeconds = 180
    #expect(TSSScoring.rescored(stored(day, swim), snapshot: css) == 100)
}

@Test func aRaceIsRescoredWholeOrNotAtAll() {
    func race(_ run: [String: Any]) -> SeasonWorkout {
        stored(date(2026, 2, 1), ["sport": "multi_sport", "duration_minutes": 120], segments: [
            WorkoutSegment(offsetSeconds: 0, sourceId: "a", tss: 50, details: ride(200)),
            WorkoutSegment(offsetSeconds: 3600, details: ["sport": "transition", "duration_minutes": 2]),
            WorkoutSegment(offsetSeconds: 3720, sourceId: "b", tss: 60, details: run),
        ])
    }
    var fast = now
    fast.lactateThrPaceSeconds = 300
    let run: [String: Any] = ["sport": "running", "duration_minutes": 60, "running": ["normalized_pace_s_per_km": 300]]
    #expect(TSSScoring.rescored(race(run), snapshot: fast) == 164)
    #expect(TSSScoring.rescored(race(run), snapshot: now) == nil)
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
