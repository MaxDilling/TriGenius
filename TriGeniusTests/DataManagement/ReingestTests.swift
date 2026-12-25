import Foundation
import SwiftData
import Testing
@testable import TriGenius

/// A history re-fetch (`GarminService.ingestVersion` raised) rewrites the source's data and
/// nothing the athlete entered.
@MainActor
final class ReingestTests {
    private let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).store")
    private let store: TrainingDataStore
    private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000))

    init() throws {
        store = TrainingDataStore(container: try ModelContainer(
            for: TrainingDataStore.schema,
            configurations: ModelConfiguration(schema: TrainingDataStore.schema, url: url, cloudKitDatabase: .none)))
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    private func activity(_ id: String, sport: String = "running", details: [String: Any] = [:],
                          paceCurve: String = "", version: Int) -> IngestedActivity {
        IngestedActivity(
            id: id, source: String(id.prefix { $0 != ":" }), date: day, sport: sport, name: "Watch name",
            durationMinutes: 50, distanceKm: 10,
            detailsJSON: String(compactJSON: details.merging(["sport": sport, "distance_km": 10, "time": "07:30"]) { $1 }),
            powerCurveJSON: "", paceCurveJSON: paceCurve, streamsData: Data(), segmentsJSON: "",
            zoneSamples: [:], legZoneSamples: [:], ingestVersion: version)
    }

    private func outdated() -> Set<String> {
        store.idsNeedingFetch(["garmin:1", "garmin:2"], source: "garmin", version: 2)
    }

    private let curve = #"{"best":[{"m":400,"s":95.2}]}"#

    @Test func athleteEditsOutliveARefetch() throws {
        store.ingest([activity("garmin:1", details: ["feel": 2, "notes": "from the watch"], version: 1)])
        store.renameActivity(id: "garmin:1", name: "Threshold test")
        store.overrideDistance(activityId: "garmin:1", distanceKm: 10.4)
        #expect(store.setWorkoutFeedback(activityId: "garmin:1", feel: 5, rpe: 7, note: "legs heavy"))
        #expect(outdated() == ["garmin:1", "garmin:2"])

        store.ingest([activity("garmin:1", details: ["feel": 2, "notes": "from the watch"], paceCurve: curve, version: 2)])
        let row = try #require(store.activity(id: "garmin:1"))
        #expect(store.count == 1)
        #expect(row.name == "Threshold test")
        #expect(row.distanceKm == 10.4)
        #expect(row.details["feel"] as? Int == 5)
        #expect(row.details["rpe"] as? Int == 7)
        #expect(row.details["notes"] as? String == "legs heavy")
        #expect(row.paceCurveJSON == curve)
        #expect(outdated() == ["garmin:2"])
    }

    @Test func correctedStrengthSetsOutliveARefetch() throws {
        let recorded: [String: Any] = ["strength": ["exercises": [["exercise_name": "Squat", "sets": [["reps": 5]]]]]]
        store.ingest([activity("garmin:1", sport: "strength_training", details: recorded, version: 1)])
        store.overrideStrengthSets(activityId: "garmin:1", exercises: [["exercise_name": "Front squat", "sets": [["reps": 8]]]])

        store.ingest([activity("garmin:1", sport: "strength_training", details: recorded, version: 2)])
        let strength = try #require(store.activity(id: "garmin:1")?.details["strength"] as? [String: Any])
        #expect((strength["exercises"] as? [[String: Any]])?.first?["exercise_name"] as? String == "Front squat")
    }

    /// A plan paired by hand stays one row with its activity, plan and rating intact; undoing
    /// the pairing afterwards takes the re-fetched actuals along.
    @Test func aPairingOutlivesARefetch() throws {
        store.context.insert(WorkoutRecord(id: "local:p", source: "local", date: day, sport: "running", name: "10 km easy",
                                           isPlanned: true, targetTSS: 60, stepsJSON: #"[{"type":"main"}]"#, notes: "stay in z2"))
        store.ingest([activity("garmin:1", version: 1)])
        store.linkActual(activityId: "garmin:1", toPlanId: "local:p")
        #expect(store.setWorkoutFeedback(activityId: "local:p", feel: 4, rpe: nil, note: nil))
        #expect(outdated() == ["garmin:1", "garmin:2"])

        store.ingest([activity("garmin:1", paceCurve: curve, version: 2)])
        let plan = try #require(store.activity(id: "local:p"))
        #expect(store.count == 1)
        #expect(plan.isPlanned)
        #expect(plan.externalRefs[TrainingDataStore.completedRefKey] == "garmin:1")
        #expect((plan.name, plan.targetTSS, plan.stepsJSON, plan.notes) == ("10 km easy", 60, #"[{"type":"main"}]"#, "stay in z2"))
        #expect(plan.details["feel"] as? Int == 4)
        #expect(plan.paceCurveJSON == curve)

        store.unlinkActual(planId: "local:p")
        #expect(store.activity(id: "garmin:1")?.paceCurveJSON == curve)
        let open = try #require(try store.context.fetch(FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == "local:p" })).first)
        #expect(open.paceCurveJSON == "")
    }

    /// The app's own live strength session belongs to no source's re-fetch.
    @Test func aLiveStrengthSessionIsNeverOutdated() {
        store.ingest([activity("app:1", sport: "strength", version: 0)])
        #expect(store.oldestOutdatedActivity(source: "garmin", version: 2) == nil)
        store.ingest([activity("garmin:1", version: 1)])
        #expect(store.oldestOutdatedActivity(source: "garmin", version: 2) == day)
        #expect(store.count == 2)
    }

    /// Garmin and Apple Health runs from before the times were stored are reported, not dropped.
    @Test func aRunWithoutTimesIsNotLoaded() {
        store.ingest([activity("garmin:1", version: 1), activity("garmin:2", paceCurve: curve, version: 2),
                      activity("healthkit:1", version: 0), activity("garmin:3", sport: "cycling", version: 2)])
        let result = store.paceCurve(from: day, to: day)
        #expect(result.points.map(\.seconds) == [95.2])
        #expect(result.points.first?.activityId == "garmin:2")
        #expect(result.notLoaded == [.garmin: 1, .appleHealth: 1])
    }
}
