import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for the activity list. Update alongside Analytics/ActivityList.swift.

private let cal = Calendar.current
private let monday = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000))
private func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: monday)! }

@MainActor
private func item(_ name: String, _ sport: String, on d: Int, minutes: Double = 60, km: Double = 10,
                  tss: Double? = 50, legs: [[String: Any]] = [],
                  sets: [StrengthSets.SetRow]? = nil) -> ActivityListItem {
    let segments = legs.map { WorkoutSegment(offsetSeconds: 0, sourceId: nil, tss: $0["tss"] as? Double,
                                             tssBasis: nil, details: $0) }
    return ActivityListItem(WorkoutRecord(
        id: name, source: "garmin", date: day(d), sport: sport, name: name, isCompleted: true,
        durationMinutes: minutes, distanceKm: km, tss: tss,
        segmentsJSON: segments.isEmpty ? "" : WorkoutSegments.encode(segments)), strengthSets: sets)
}

@MainActor
private func plan(_ name: String, _ sport: String, on d: Int, minute: Int? = nil, tss: Double, minutes: Double = 60) -> ActivityListItem {
    ActivityListItem(plan: WorkoutRecord(id: name, source: "local", date: day(d), sport: sport, name: name, startMinute: minute,
                                         isPlanned: true, targetDurationMinutes: minutes, targetTSS: tss),
                     recovery: [], thresholds: PerformanceSnapshot())
}

/// The past side of the list on a day after every sample.
@MainActor
private func past(_ items: [ActivityListItem], filter: ActivityFilter, query: String) -> [ActivityWeek] {
    ActivityList.timeline(items, filter: filter, query: query, today: day(9)).past
}

@MainActor
private func sample() -> [ActivityListItem] {
    [item("Brick", "multi_sport", on: 8, minutes: 90, km: 50, tss: 100, legs: [
        ["sport": "cycling", "duration_minutes": 60.0, "distance_km": 40.0, "tss": 60.0],
        ["sport": "running", "duration_minutes": 30.0, "distance_km": 10.0, "tss": 40.0]]),
     item("Munich Cycling", "cycling", on: 7, minutes: 120, km: 60, tss: 90),
     item("FTP-Test 20 min", "cycling", on: 2, tss: 80),
     item("Lockerer Lauf", "running", on: 0, minutes: 45, km: 8, tss: nil)]
}

@MainActor
@Test func weeks_groupNewestFirstWithWholeSessionTotals() {
    let weeks = past(sample(), filter: .all, query: "")
    #expect(weeks.map(\.weekStart) == [day(7), day(0)])
    #expect(weeks.map { $0.items.map(\.name) } == [["Brick", "Munich Cycling"], ["FTP-Test 20 min", "Lockerer Lauf"]])
    #expect(weeks[0].totals.load.tss == 190)             // 100 + 90
    #expect(weeks[0].totals.durationMinutes == 210) // 90 + 120
    #expect(weeks[1].totals.load.tss == 80)              // nil TSS adds nothing
    #expect(weeks[1].totals.sessions == 2)
}

@MainActor
@Test func sportFilter_listsMultisportWholeButCountsOnlyItsLegs() {
    let weeks = past(sample(), filter: .sport(.run), query: "")
    #expect(weeks.map { $0.items.map(\.name) } == [["Brick"], ["Lockerer Lauf"]])
    #expect(weeks[0].totals.load.tss == 40)
    #expect(weeks[0].totals.distanceKm == 10)
    #expect(weeks[0].totals.durationMinutes == 30)
    #expect(weeks[1].totals.distanceKm == 8)
}

@MainActor
@Test func multisportFilter_listsOnlyMultisportWithWholeSessionTotals() {
    let weeks = past(sample(), filter: .multisport, query: "")
    #expect(weeks.map { $0.items.map(\.name) } == [["Brick"]])
    #expect(weeks[0].totals.load.tss == 100)
    #expect(weeks[0].totals.durationMinutes == 90)
}

@MainActor
@Test func search_needsEveryWordCaseInsensitive() {
    #expect(past(sample(), filter: .all, query: "ftp").flatMap(\.items).map(\.name) == ["FTP-Test 20 min"])
    #expect(past(sample(), filter: .all, query: "munich RUN").isEmpty)
    #expect(past(sample(), filter: .all, query: "brick run").flatMap(\.items).map(\.name) == ["Brick"])
}

@MainActor
@Test func strengthWithSets_totalsInPointsBesideTheTSS() {
    let sets = Array(repeating: StrengthSets.SetRow(exerciseId: "back_squat", reps: 5), count: 4)
    let items = sample() + [item("Gym", "strength_training", on: 0, tss: 20, sets: sets)]
    #expect(past(items, filter: .all, query: "")[1].totals.load == TrainingLoad(tss: 80, strengthPoints: 12))
    #expect(past(items, filter: .sport(.strength), query: "")[0].totals.load == TrainingLoad(strengthPoints: 12))
}

@MainActor
@Test func strengthWithoutSets_totalsItsTSSAsStrength() {
    let items = sample() + [item("Gym", "strength_training", on: 0, tss: 20, sets: [])]
    #expect(past(items, filter: .all, query: "")[1].totals.load == TrainingLoad(tss: 80, strengthTSS: 20))
    #expect(past(items, filter: .sport(.strength), query: "")[0].totals.load == TrainingLoad(strengthTSS: 20))
}

@MainActor
@Test func timeline_splitsAtTodayAndNeverAddsPlannedToDone() {
    let items = [plan("Race", "running", on: 21, tss: 200, minutes: 100), plan("Later", "running", on: 11, tss: 70),
                 plan("Tonight", "cycling", on: 9, minute: 1080, tss: 40, minutes: 45), item("This morning", "swimming", on: 9, tss: 30),
                 plan("Missed", "running", on: 8, tss: 60)] + sample()
    let list = ActivityList.timeline(items, filter: .all, query: "", today: day(9).addingTimeInterval(20 * 3600))
    #expect(list.upcoming.map { $0.items.map(\.name) } == [["Race"], ["Later", "Tonight"]])
    #expect(list.upcoming.map(\.weekStart) == [day(21), day(7)])
    #expect(list.upcoming[1].totals.load.tss == 110)            // 70 + 40, today's plan although its time has passed
    #expect(list.upcoming[1].totals.durationMinutes == 105)     // 60 + 45
    #expect(list.past[0].weekStart == day(7))
    #expect(list.past[0].items.map(\.name) == ["This morning", "Missed", "Brick", "Munich Cycling"])
    #expect(list.past[0].totals.load.tss == 220)                // 30 + 100 + 90, the missed 60 left out
    #expect(list.past[0].totals.sessions == 3)
}

@MainActor
@Test func timeline_searchAndFilterReachPlans() {
    let items = [plan("Long Run", "running", on: 11, tss: 70), plan("Spin", "cycling", on: 10, tss: 40)] + sample()
    #expect(ActivityList.timeline(items, filter: .sport(.run), query: "", today: day(9)).upcoming.flatMap(\.items).map(\.name) == ["Long Run"])
    let found = ActivityList.timeline(items, filter: .all, query: "spin", today: day(9))
    #expect(found.upcoming.flatMap(\.items).map(\.name) == ["Spin"])
    #expect(found.past.isEmpty)
}

/// In a recovery week the row and the week both count what will be done. Only
/// a plan still ahead is lightened, so the days follow the clock.
@MainActor
@Test func plannedTotals_countTheLighterSession() {
    let date = cal.date(byAdding: .day, value: 7, to: cal.startOfDay(for: .now))!
    let recovery: Set = [TrainingVolume.weekStart(of: date)], thresholds = PerformanceSnapshot()
    let record = WorkoutRecord(id: "p", source: "local", date: date, sport: "running", name: "Easy", isPlanned: true,
                               targetDurationMinutes: 60, targetTSS: 60,
                               stepsJSON: #"[{"type": "interval", "duration_seconds": 3600}]"#)
    let plan = ActivityListItem(plan: record, recovery: recovery, thresholds: thresholds)
    #expect(plan.plan?.isLighter == true)
    #expect(plan.durationMinutes == 40)                         // 60 × 0.65 = 39, to the next 5 minutes
    let totals = ActivityList.timeline([plan], filter: .all, query: "").upcoming[0].totals
    #expect(totals.durationMinutes == plan.durationMinutes)
    #expect(totals.load.tss == plan.load.tss)
}
