import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `YearReview`. Update alongside Analytics/YearReview.swift.

private let cal = Calendar.current
private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day))!
}
private let today = date(2026, 3, 31).addingTimeInterval(15 * 3600)
private let season = Season(year: 2026, today: today)

@Test func theAppOffersTheYearFromMidDecemberToTheEndOfJanuary() {
    #expect(YearReview.featuredYear(on: date(2026, 12, 14)) == nil)
    #expect(YearReview.featuredYear(on: date(2026, 12, 15)) == 2026)
    #expect(YearReview.featuredYear(on: date(2027, 1, 31)) == 2026)
    #expect(YearReview.featuredYear(on: date(2027, 2, 1)) == nil)
}

@MainActor
private func workout(_ day: Date, _ sport: String = "running", minutes: Double = 60, km: Double = 10,
                     name: String = "Session") -> ActivityListItem {
    ActivityListItem(WorkoutRecord(id: UUID().uuidString, source: "garmin", date: day, sport: sport, name: name,
                                   durationMinutes: minutes, distanceKm: km), strengthSets: nil)
}

@MainActor
private func review(_ items: [ActivityListItem], routes: Int = 0, pace: PaceCurve.Curve = .init(), previousPace: PaceCurve.Curve = .init(),
                    power: [PowerCurve.Point] = [], markers: [SeasonMarker] = [], heart: YearHeart? = nil, streak: Int = 0) -> YearReview {
    let streams: [WorkoutStreams.Metric: [Double?]] = [.latitude: [48.1, 48.2], .longitude: [11.5, 11.5]]
    let first = items.map(\.start).min()
    var totals = YearTotals([], season: season)
    totals.heart = heart
    return YearReview(SeasonComparison(items, season: season, firstWorkout: first, today: today), firstWorkout: first, today: today,
                      .init(items: items, routes: (0..<routes).compactMap { _ in RouteLine(family: .run, streams: streams) },
                            pace: pace, previousPace: previousPace, power: power, markers: markers, totals: totals, streak: streak))
}

private func run(_ meters: Double, _ seconds: Double) -> PaceCurve.Point {
    .init(meters: meters, seconds: seconds, activityId: "a", activityName: "Run", date: date(2026, 2, 1))
}
private func ride(_ seconds: Int, _ watts: Double) -> PowerCurve.Point {
    .init(durationSeconds: seconds, watts: watts, activityId: "b", activityName: "Ride", date: date(2026, 2, 1))
}

@Test @MainActor func aYearWithoutWorkoutsHasNoStory() {
    #expect(review([]).pages.isEmpty)
    #expect(review([workout(date(2025, 5, 1))]).pages.isEmpty)
}

@Test @MainActor func aThinYearMakesAShortStory() {
    #expect(review([workout(date(2026, 1, 5), "strength_training", km: 0)]).pages == [.opening, .hours, .finale])
    #expect(review([workout(date(2026, 1, 5)), workout(date(2026, 1, 6))], routes: 2, streak: 1).pages
            == [.opening, .hours, .distance, .longest, .finale])
}

/// Twenty evenings in a row, the last one three hours long. By group, the strong pages first:
/// streak, heartbeats, clock, row; distance, routes; marker, longest, week, effort. One of each
/// in turn makes eight before the row and the effort have theirs.
@Test @MainActor func aFullYearTellsTheStrongestPagesOfEachKind() {
    let marker = SeasonMarker("cycling_ftp", now: MarkerReading(value: 262, basis: .manual), days: [season.start]) { _ in
        MarkerReading(value: 248, basis: .manual)
    }
    let evenings = (1...20).map { workout(date(2026, 1, $0).addingTimeInterval(18.5 * 3600), minutes: $0 == 20 ? 180 : 60) }
    let full = review(evenings, routes: 3, pace: .init(points: [run(10_000, 2985)]), markers: [marker].compactMap(\.self),
                      heart: YearHeart(beats: 1_200_000, minutes: 8000, counted: 20, workouts: 20), streak: 4)
    #expect(full.pages == [.opening, .hours, .clock, .distance, .routes, .longest, .week, .heartbeats, .marker, .streak, .kind, .finale])
    #expect(full.marker?.from == 248)
    #expect(full.marker?.to == 262)
}

/// Two workouts on January 2, one on January 4, the season ending with March 31.
@Test @MainActor func theDaysHoldTheirOwnMinutes() {
    let days = review([workout(date(2026, 1, 2)), workout(date(2026, 1, 2), minutes: 30), workout(date(2026, 1, 4), minutes: 45)])
    #expect(days.days.count == 90)
    #expect(days.days.prefix(5).map { ($0 * 1000).rounded() / 1000 } == [0, 90, 0, 45, 0])
    #expect(days.volume.trainedDays == 2)
}

@Test @MainActor func onlySwimBikeAndRunMakeTheDistance() {
    let it = review([workout(date(2026, 1, 2), "lap_swimming", km: 2.5), workout(date(2026, 1, 3), "cycling", km: 80),
                     workout(date(2026, 1, 4), km: 0.4), workout(date(2026, 1, 5), "hiking", km: 12)])
    #expect(it.distances.map(\.family) == [.swim, .bike])
    #expect(it.distanceKm == 82.5)
}

/// Of two equally long ones the first.
@Test @MainActor func theLongestWorkoutIsTheOneThatTookTheMostTime() {
    let it = review([workout(date(2026, 1, 9), minutes: 90, name: "Second"), workout(date(2026, 1, 3), minutes: 90, km: 15, name: "First"),
                     workout(date(2026, 1, 4), "cycling", minutes: 80, km: 50), workout(date(2025, 7, 1), minutes: 400)])
    #expect(it.longest == .init(workout(date(2026, 1, 3), minutes: 90, km: 15, name: "First")))
    #expect(it.ends?.first.name == "First")
    #expect(it.ends?.last.name == "Second")
}

@Test @MainActor func theEffortComesFromTheSportWithMoreTime() {
    let runner = [workout(date(2026, 1, 2), minutes: 60), workout(date(2026, 1, 3), "cycling", minutes: 50)]
    let cyclist = [workout(date(2026, 1, 2), minutes: 60), workout(date(2026, 1, 3), "cycling", minutes: 70)]
    let pace = PaceCurve.Curve(points: [run(1000, 200), run(5000, 1300), run(10_000, 2985)]), power = [ride(300, 320), ride(1200, 268.4)]
    #expect(review(runner, pace: pace, power: power).effort == .run([run(10_000, 2985), run(5000, 1300)], before: nil))
    #expect(review(cyclist, pace: pace, power: power).effort == .bike([ride(1200, 268.4), ride(300, 320)], before: nil))
    #expect(review(cyclist, pace: pace).effort == .run([run(10_000, 2985), run(5000, 1300)], before: nil))
    #expect(review(runner).effort == nil)
}

/// The year before is told only where it was slower.
@Test @MainActor func theEffortKnowsTheYearBeforeItBeat() {
    let runner = [workout(date(2026, 1, 2))], pace = PaceCurve.Curve(points: [run(10_000, 2985)])
    #expect(review(runner, pace: pace, previousPace: .init(points: [run(10_000, 3060)])).effort == .run([run(10_000, 2985)], before: 3060))
    #expect(review(runner, pace: pace, previousPace: .init(points: [run(10_000, 2900)])).effort == .run([run(10_000, 2985)], before: nil))
}

/// A run whose times aren't loaded yet may be the fastest one.
@Test @MainActor func missingRunTimesLeaveTheFastestRunOut() {
    let pace = PaceCurve.Curve(points: [run(5000, 1300)], notLoaded: [.garmin: 1])
    #expect(review([workout(date(2026, 1, 2))], pace: pace).effort == nil)
}

/// FTP 248 to 262 W are 14 W; the largest gain in its own steps leads, and only improvements count.
@Test @MainActor func theMarkerIsTheLargestImprovement() {
    func marker(_ key: String, _ from: Double, _ to: Double, settled: Bool = true) -> SeasonMarker? {
        SeasonMarker(key, now: MarkerReading(value: to, basis: .manual, isSettled: settled), days: [season.start]) { _ in
            MarkerReading(value: from, basis: .manual)
        }
    }
    let one = [workout(date(2026, 1, 2))]
    #expect(review(one, markers: [marker("cycling_ftp", 262, 248)].compactMap(\.self)).marker == nil)
    #expect(review(one, markers: [marker("cycling_ftp", 248, 262, settled: false)].compactMap(\.self)).marker == nil)
    let both = [marker("cycling_ftp", 248, 262), marker("running_ftp", 300, 380)].compactMap(\.self)
    #expect(review(one, markers: both).marker?.key == "running_ftp")
}
