import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `PartySummary` and `PartyComparison`. Update alongside Analytics/PartySummary.swift.

private let cal = Calendar.current
private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day))!
}

private func summary(_ name: String = "Anna", year: Int = 2026, days: Int = 100, isComplete: Bool = true, workouts: Int = 50,
                     minutes: Int = 3000, trainedDays: Int = 40, sports: [PartySummary.Sport] = [], runs: [PartySummary.Run] = []) -> PartySummary {
    .init(name: name, year: year, days: days, isComplete: isComplete, workouts: workouts, minutes: minutes, trainedDays: trainedDays,
          sports: sports, runs: runs)
}
private func sport(_ family: SportFamily, meters: Int?, longest: Int? = nil, minutes: Int = 600) -> PartySummary.Sport {
    .init(family: family, workouts: 10, minutes: minutes, meters: meters, longestMeters: longest)
}
private func survives(_ summary: PartySummary) throws -> Bool {
    do { return try PartySummary.read(summary.encoded()) == summary } catch PartySummary.Failure.unreadable { return false }
}
private func failure(_ text: String) -> PartySummary.Failure? {
    do { _ = try PartySummary.read(Data(text.utf8)); return nil } catch { return error }
}

// MARK: What is sent

/// 100 minutes, 2 days; the brick's 5 km run counts for running, the hike for the totals only.
@Test @MainActor func aSummaryHoldsTotalsAndBests() {
    func item(_ day: Int, _ sport: String, _ minutes: Double, _ km: Double) -> ActivityListItem {
        ActivityListItem(WorkoutRecord(id: UUID().uuidString, source: "garmin", date: date(2026, 1, day), sport: sport, name: "Secret name",
                                       durationMinutes: minutes, distanceKm: km), strengthSets: nil)
    }
    let items = [item(2, "running", 30, 5), item(2, "running", 40, 8.1234), item(3, "strength_training", 20, 0), item(3, "hiking", 10, 1)]
    let season = Season(year: 2026, today: date(2026, 1, 10))
    let pace = PaceCurve.Curve(points: [1000, 5000].map { .init(meters: $0, seconds: 1300.6, activityId: "a", activityName: "Run", date: date(2026, 1, 2)) })
    func make(_ pace: PaceCurve.Curve) -> PartySummary {
        PartySummary(name: " Anna\n", volume: SeasonVolume(items, season: season, firstWorkout: date(2026, 1, 2)), items: items, season: season,
                     isComplete: true, pace: pace)
    }
    #expect(make(pace) == .init(name: "Anna", year: 2026, days: 10, isComplete: true, workouts: 4, minutes: 100, trainedDays: 2, sports: [
        .init(family: .run, workouts: 2, minutes: 70, meters: 13_123, longestMeters: 8123),
        .init(family: .strength, workouts: 1, minutes: 20, meters: nil, longestMeters: nil),
    ], runs: [.init(meters: 5000, seconds: 1301)]))
    var missing = pace
    missing.notLoaded = [.garmin: 1]
    #expect(make(missing).runs.isEmpty)
}

/// Everything on the wire, by name: a new key here is something new the athlete shares.
@Test func nothingElseIsSent() throws {
    let full = summary(sports: [sport(.run, meters: 5000, longest: 5000)], runs: [.init(meters: 5000, seconds: 1300)])
    let root = try #require(try JSONSerialization.jsonObject(with: full.encoded()) as? [String: Any])
    #expect(Set(root.keys) == ["version", "summary"])
    let body = try #require(root["summary"] as? [String: Any])
    #expect(Set(body.keys) == ["name", "year", "days", "isComplete", "workouts", "minutes", "trainedDays", "sports", "runs"])
    #expect(Set(try #require((body["sports"] as? [[String: Any]])?.first).keys) == ["family", "workouts", "minutes", "meters", "longestMeters"])
    #expect(Set(try #require((body["runs"] as? [[String: Any]])?.first).keys) == ["meters", "seconds"])
}

// MARK: What is received

@Test func aSummarySurvivesTheWay() throws {
    #expect(try survives(summary(sports: [sport(.swim, meters: 40_000, longest: 3800), sport(.strength, meters: nil)],
                                 runs: [.init(meters: 5000, seconds: 1300), .init(meters: 42_195, seconds: 12_000)])))
    #expect(try survives(summary(workouts: 0, minutes: 0, trainedDays: 0)))
}

@Test func nonsenseIsNotShown() {
    for text in ["", "{}", "null", "[]", "hello", "{\"version\":1}", "{\"version\":1,\"summary\":{}}", "{\"version\":\"1\"}"] {
        #expect(failure(text) == .unreadable)
    }
    #expect(failure(String(repeating: " ", count: PartySummary.maxBytes) + "{\"version\":1}") == .unreadable)
}

@Test func anotherVersionSaysSo() {
    #expect(failure("{\"version\":2,\"summary\":{\"anything\":true}}") == .version(2))
    #expect(failure("{\"version\":0}") == .version(0))
}

@Test func impossibleValuesAreNotShown() throws {
    #expect(try !survives(summary(year: 99_999)))
    #expect(try !survives(summary(days: 0)))
    #expect(try !survives(summary(days: 367)))
    #expect(try !survives(summary(minutes: -1)))
    #expect(try !survives(summary(minutes: 100 * 1440 + 1)))
    #expect(try !survives(summary(workouts: 30, trainedDays: 31)))
    #expect(try !survives(summary(trainedDays: 101)))
    #expect(try !survives(summary(workouts: .max)))
    #expect(try !survives(summary(sports: [sport(.run, meters: 5), sport(.run, meters: 5)])))
    #expect(try !survives(summary(sports: [sport(.run, meters: -5)])))
    #expect(try !survives(summary(sports: [sport(.run, meters: 5000, longest: 5001)])))
    #expect(try !survives(summary(sports: [sport(.run, meters: nil, longest: 1)])))
    #expect(try !survives(summary(runs: [.init(meters: 5000, seconds: 600)])))
    #expect(try !survives(summary(runs: [.init(meters: 1234, seconds: 600)])))
}

@Test func aNameIsOneShortVisibleLine() throws {
    #expect(PartySummary.cleanName("  Max\nMuster\u{202E}mann ") == "MaxMustermann")
    #expect(PartySummary.cleanName(" \u{200B}\n") == nil)
    #expect(PartySummary.cleanName(String(repeating: "a", count: 99))?.count == 24)
    let family = String(repeating: "👨‍👩‍👧", count: 24)
    #expect(try #require(PartySummary.cleanName(family)).utf8.count <= 60)
    #expect(try PartySummary.read(summary("\u{200B}").encoded()).name == "Your friend")
}

// MARK: Comparison

@Test func onlyTheSameDaysCompare() {
    #expect(PartyComparison(left: summary(), right: summary("Ben")) != nil)
    #expect(PartyComparison(left: summary(), right: summary("Ben", days: 99)) == nil)
    #expect(PartyComparison(left: summary(), right: summary("Ben", year: 2025)) == nil)
}

@Test func whoDidMoreIsAhead() throws {
    let it = try #require(PartyComparison(left: summary(minutes: 3000, trainedDays: 40), right: summary("Ben", minutes: 2250, trainedDays: 40)))
    #expect(it.minutes == .init(left: 3000, right: 2250, ahead: .left))
    #expect(it.minutes.difference == 750)
    #expect(it.trainedDays.ahead == nil)
    #expect(it.togetherMinutes == 5250)
    #expect(it.togetherWorkouts == 100)
}

/// No swimming on one side is not recorded: neither zero nor behind.
@Test func aMissingValueIsNeverALoss() throws {
    let it = try #require(PartyComparison(
        left: summary(sports: [sport(.swim, meters: 40_000, longest: 3000), sport(.run, meters: 300_000, longest: 21_100)]),
        right: summary("Ben", sports: [sport(.run, meters: 300_040, longest: 30_000), sport(.strength, meters: nil)])))
    #expect(it.distances.map(\.family) == [.swim, .run])
    #expect(it.distances[0].pair == .init(left: 40_000, right: nil, ahead: nil))
    // 40 m apart both read 300.0 km.
    #expect(it.distances[1].pair == .init(left: 300_000, right: 300_000, ahead: nil))
    #expect(it.longest[1].pair.ahead == .right)
    #expect(it.togetherMeters == 640_040)
}

@Test func theFasterTimeIsAhead() throws {
    let it = try #require(PartyComparison(left: summary(runs: [.init(meters: 5000, seconds: 1300), .init(meters: 10_000, seconds: 2900)]),
                                          right: summary("Ben", runs: [.init(meters: 10_000, seconds: 2850)])))
    #expect(it.runs.map(\.meters) == [5000, 10_000])
    #expect(it.runs[0].pair == .init(left: 1300, right: nil, ahead: nil))
    #expect(it.runs[1].pair == .init(left: 2900, right: 2850, ahead: .right))
}

@Test func recordsThatBeginLaterPutNobodyAhead() throws {
    let it = try #require(PartyComparison(left: summary(), right: summary("Ben", isComplete: false, minutes: 100)))
    #expect(!it.isFair)
    #expect(it.minutes == .init(left: 3000, right: 100, ahead: nil))
}

@Test func aPageComparesSomethingOrIsLeftOut() throws {
    let bare = try #require(PartyComparison(left: summary(sports: [sport(.swim, meters: 4000, longest: 1000)]),
                                            right: summary("Ben", sports: [sport(.run, meters: 5000, longest: 5000)], runs: [.init(meters: 5000, seconds: 1300)])))
    #expect(bare.pages == [.opening, .hours, .days, .finale])
    let runner = summary(sports: [sport(.run, meters: 5000, longest: 5000)], runs: [.init(meters: 5000, seconds: 1300)])
    #expect(PartyComparison(left: runner, right: runner)?.pages == PartyComparison.Page.allCases)
}
