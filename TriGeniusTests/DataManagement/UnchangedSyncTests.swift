import Foundation
import SwiftData
import Testing
@testable import TriGenius

/// A sync that brings what is already stored writes nothing, so no screen reloads; one that
/// changes anything is seen by every value kept per store state.
@MainActor
final class UnchangedSyncTests {
    private let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).store")
    private let store: TrainingDataStore
    private let today = Calendar.current.startOfDay(for: .now)

    init() throws {
        store = TrainingDataStore(container: try ModelContainer(
            for: TrainingDataStore.schema,
            configurations: ModelConfiguration(schema: TrainingDataStore.schema, url: url, cloudKitDatabase: .none)))
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    private func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: today)! }

    /// Whether `write` counts as a change.
    private func changes(_ write: () -> Void) -> Bool {
        let before = store.revision
        write()
        return store.revision != before
    }

    private func hrv(_ value: Double) -> IngestedMetric {
        IngestedMetric(metricKey: "hrv_overnight", value: value, unit: "ms", source: "garmin", date: today)
    }

    @Test func metricsCountOnlyWhenTheyDiffer() {
        #expect(changes { store.ingestMetrics([hrv(61)]) })
        #expect(!changes { store.ingestMetrics([hrv(61)]) })
        #expect(changes { store.ingestMetrics([hrv(62)]) })
        #expect(store.storedHistory("hrv_overnight").map(\.value) == [62])
    }

    private func plan(_ id: Int, day offset: Int = 1, name: String = "Easy run", activity: String? = nil) -> IngestedScheduledWorkout {
        IngestedScheduledWorkout(id: "garmin:\(id)", source: "garmin", date: day(offset), sport: "running", name: name,
                                 targetDurationMinutes: 40, targetTSS: 35, notes: "", associatedActivityId: activity)
    }

    private func mirror(_ plans: [IngestedScheduledWorkout]) {
        store.replaceScheduled(source: "garmin", from: day(-7), to: day(28), with: plans)
    }

    @Test func calendarCountsOnlyWhenItDiffers() {
        #expect(changes { mirror([plan(1), plan(2, day: 3, activity: "77")]) })
        #expect(!changes { mirror([plan(1), plan(2, day: 3, activity: "77")]) })
        #expect(changes { mirror([plan(1, name: "Long run"), plan(2, day: 3, activity: "77")]) })
        #expect(changes { mirror([plan(1, name: "Long run")]) })
        #expect(changes { mirror([plan(1, day: 2, name: "Long run")]) })
        let left = store.scheduledWorkouts(from: day(0), to: day(28))
        #expect(left.map(\.id) == ["garmin:1"])
        #expect(left.map(\.date) == [day(2)])
        #expect(changes { mirror([]) })
        #expect(store.scheduledWorkouts(from: day(0), to: day(28)).isEmpty)
    }

    @Test func aMirroredPlanKeepsItsTimeOfDay() throws {
        mirror([plan(1)])
        let row = try #require(store.scheduledWorkouts(from: day(0), to: day(28)).first)
        row.startMinute = 450
        mirror([plan(1, name: "Long run")])
        let after = try #require(store.scheduledWorkouts(from: day(0), to: day(28)).first)
        #expect(after.name == "Long run")
        #expect(after.startMinute == 450)
    }

    @Test func fitnessFollowsEveryWrite() async {
        func activity(_ tss: Double) -> IngestedActivity {
            IngestedActivity(
                id: "garmin:9", source: "garmin", date: day(-1), sport: "running", name: "Run", durationMinutes: 60, distanceKm: 10,
                detailsJSON: String(compactJSON: ["sport": "running", "manual_tss": tss]), powerCurveJSON: "", paceCurveJSON: "",
                streamsData: Data(), segmentsJSON: "", zoneSamples: [:], legZoneSamples: [:], ingestVersion: 1)
        }
        #expect(store.fitnessHistory(days: 365, today: .now).points.isEmpty)
        await store.ingest([activity(0)])
        store.overrideTSS(activityId: "garmin:9", tss: 80)
        #expect(store.fitnessHistory(days: 365, today: .now).dailyLoad.map(\.load.tss) == [80])
        store.overrideTSS(activityId: "garmin:9", tss: 50)
        #expect(store.fitnessHistory(days: 365, today: .now).dailyLoad.map(\.load.tss) == [50])
        #expect(store.fitnessHistory(days: 365, today: day(1)).points.count == 3)
        #expect(store.fitnessHistory(days: 0, today: day(1)).points.isEmpty)
    }

    @Test func recoveryWeeksFollowTheSeasonPlan() {
        #expect(store.recoveryWeeks().isEmpty)
        store.saveATPParams(ATPParams(startDate: today, startingCTL: 40, methodology: .targetCTL, recoveryCycle: 4,
                                      maxRampRate: 5, weeklyAverageTSS: 0))
        store.upsertATPEvent(ATPEventInput(id: "a", name: "A", date: day(180), eventType: .triOlympic, priority: .a,
                                           targetCTL: 60, notes: ""))
        #expect(!store.recoveryWeeks().isEmpty)
        store.deleteATPEvent(id: "a")
        #expect(store.recoveryWeeks().isEmpty)
    }
}
