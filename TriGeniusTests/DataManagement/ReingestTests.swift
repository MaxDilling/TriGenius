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

    @Test func athleteEditsOutliveARefetch() async throws {
        await store.ingest([activity("garmin:1", details: ["feel": 2, "notes": "from the watch"], version: 1)])
        store.renameActivity(id: "garmin:1", name: "Threshold test")
        store.overrideDistance(activityId: "garmin:1", distanceKm: 10.4)
        #expect(store.setWorkoutFeedback(activityId: "garmin:1", feel: 5, rpe: 7, note: "legs heavy"))
        #expect(outdated() == ["garmin:1", "garmin:2"])

        await store.ingest([activity("garmin:1", details: ["feel": 2, "notes": "from the watch"], paceCurve: curve, version: 2)])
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

    /// "Delete all my data" while a sync still holds workouts it has fetched.
    @Test func whatWasReadBeforeAnErasureIsNotWritten() async {
        let started = store.erasures
        store.deleteTrainingAndATP()
        await store.ingest([activity("garmin:1", version: 1)], unlessErasedSince: started)
        #expect(store.count == 0)
        await store.ingest([activity("garmin:1", version: 1)], unlessErasedSince: store.erasures)
        #expect(store.count == 1)
    }

    /// Two overlapping Apple Health syncs: the earlier one deletes only what was stored when it began.
    @Test func aWorkoutAnotherSyncAddedMeanwhileStays() async {
        await store.ingest([activity("healthkit:a", version: 1), activity("healthkit:b", version: 1), activity("garmin:1", version: 1)])
        let stored = store.completedOnlyIds(source: "healthkit", from: .distantPast)
        #expect(stored == ["healthkit:a", "healthkit:b"])
        await store.ingest([activity("healthkit:new", version: 1)])
        store.deleteCompletedOnly(ids: stored.subtracting(["healthkit:a"]))
        #expect(store.completedOnlyIds(source: "healthkit", from: .distantPast) == ["healthkit:a", "healthkit:new"])
        #expect(store.activity(id: "garmin:1") != nil)
    }

    // MARK: Live strength session

    private func finishedSession() -> StrengthSession {
        let start = day.addingTimeInterval(64_800.123)
        var session = StrengthSession(planId: "local:s", planName: "Strength", sport: "strength_training", plannedMinutes: 40,
                                      steps: [["type": "exercise", "exercise": "Push-up", "sets": 1, "reps": 10]], at: start)
        session.endedAt = start.addingTimeInterval(1800)
        return session
    }

    @Test func aSessionSavedAgainAfterAKillIsStoredOnce() async throws {
        store.ingestScheduled([IngestedScheduledWorkout(id: "local:s", source: "local", date: day, sport: "strength_training", name: "Strength",
                                                        targetDurationMinutes: 40, targetTSS: nil, notes: "", stepsJSON: "[]")])
        let sync = DataSyncCoordinator(store: store) { UnavailableWorkoutTarget(target: $0) }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try JSONEncoder().encode(finishedSession()).write(to: file)

        // Killed before it was stored: offered again, and its id outlives the file.
        let restored = try #require(LiveStrengthController.restored(from: file, store: store))
        #expect(restored.activityId == finishedSession().activityId)
        await sync.saveLiveStrength(finishedSession(), workout: nil)
        await sync.saveLiveStrength(restored, workout: nil)
        let rows = try store.context.fetch(FetchDescriptor<WorkoutRecord>())
        #expect(rows.map(\.id) == ["local:s"] && rows.first?.isCompleted == true)

        // Killed after it: nothing left to save.
        #expect(LiveStrengthController.restored(from: file, store: store) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    private let scorable: [String: Any] = ["duration_minutes": 50, "hr_zones_seconds": ["z2": 1800]]

    @Test func anEnteredTSSOutlivesEveryRescoreAndCanBeTakenBack() async throws {
        await store.ingest([activity("garmin:1", details: scorable, version: 1)])
        let row = try #require(store.activity(id: "garmin:1"))
        let computed = try #require(row.tss)
        let basis = row.tssBasis
        #expect(computed != 90)

        #expect(store.overrideTSS(activityId: "garmin:1", tss: 90))
        func isEntered() -> Bool { row.tss == 90 && row.tssBasis == "entered by the athlete" }
        #expect(isEntered())
        await store.ingest([activity("garmin:1", details: scorable, version: 2)])
        #expect(isEntered())
        await store.rescoreAllActivities()
        #expect(isEntered())
        store.rescoreActivity(id: "garmin:1")
        store.overrideDistance(activityId: "garmin:1", distanceKm: 10.4)
        #expect(store.setWorkoutFeedback(activityId: "garmin:1", feel: 4, rpe: nil, note: nil))
        #expect(isEntered())

        #expect(store.dailyLoad(from: day, to: day).map(\.load) == [TrainingLoad(tss: 90)])
        #expect(store.activityListItems().first?.load == TrainingLoad(tss: 90))
        let answer = try #require(await store.coachDatabase()).run("SELECT tss, tss_basis FROM workouts")
        let cells = try #require((answer.jsonObject?["rows"] as? [[Any]])?.first)
        #expect(Coerce.double(cells[0]) == 90)
        #expect(cells[1] as? String == "entered by the athlete")

        #expect(store.overrideTSS(activityId: "garmin:1", tss: nil))
        #expect(row.tss == computed)
        #expect(row.tssBasis == basis)
        #expect(row.details["feel"] as? Int == 4)
    }

    @Test func aWorkoutWithoutAScoreTakesAnEnteredTSS() async throws {
        await store.ingest([activity("garmin:1", version: 1)])
        let row = try #require(store.activity(id: "garmin:1"))
        #expect(row.tss == nil)
        store.overrideTSS(activityId: "garmin:1", tss: 35)
        #expect(row.tss == 35)
        store.overrideTSS(activityId: "garmin:1", tss: nil)
        #expect(row.tss == nil)
        #expect(row.tssBasis == nil)
    }

    @Test func anEnteredTSSStaysOnTheRowAcrossPairing() async throws {
        store.context.insert(WorkoutRecord(id: "local:p", source: "local", date: day, sport: "running", name: "Easy",
                                           isPlanned: true, targetTSS: 60))
        await store.ingest([activity("garmin:1", details: scorable, version: 1)])
        store.overrideTSS(activityId: "garmin:1", tss: 90)
        store.linkActual(activityId: "garmin:1", toPlanId: "local:p")
        #expect(store.activity(id: "local:p")?.tss == 90)
        #expect(store.activity(id: "garmin:1")?.id == "local:p")
        #expect(store.activity(id: "1")?.id == "local:p")
        #expect(store.activity(id: "2") == nil)
        await store.ingest([activity("garmin:1", details: scorable, version: 2)])
        #expect(store.activity(id: "local:p")?.tss == 90)
        store.unlinkActual(planId: "local:p")
        #expect(store.activity(id: "garmin:1")?.tss == 90)
    }

    /// Without sets the number counts as strength, named as entered; with sets the points stand.
    @Test func anEnteredTSSOnStrength() async throws {
        let sets: [String: Any] = ["strength": ["exercises": [["exercise_name": "Squat", "sets": [["reps": 5]]]]]]
        await store.ingest([activity("garmin:1", sport: "strength_training", version: 1),
                      activity("garmin:2", sport: "strength_training", details: sets, version: 1)])
        #expect(store.overrideTSS(activityId: "garmin:1", tss: 40))
        #expect(!store.overrideTSS(activityId: "garmin:2", tss: 40))
        #expect(store.activity(id: "garmin:1")?.trainingLoad == TrainingLoad(enteredStrengthTSS: 40))
        #expect(store.activity(id: "garmin:2")?.trainingLoad == TrainingLoad(strengthPoints: 3))
    }

    /// Bike and run leg with 20 km and a score of their own; the parent has no intensity.
    private func brick() -> IngestedActivity {
        func leg(_ sport: String, z2: Int) -> WorkoutSegment {
            WorkoutSegment(offsetSeconds: 0, details: ["sport": sport, "duration_minutes": 60, "distance_km": 10,
                                                       "hr_zones_seconds": ["z2": z2]])
        }
        return IngestedActivity(
            id: "garmin:1", source: "garmin", date: day, sport: "multi_sport", name: "Brick",
            durationMinutes: 120, distanceKm: 20, detailsJSON: "{}", powerCurveJSON: "", paceCurveJSON: "", streamsData: Data(),
            segmentsJSON: WorkoutSegments.encode([leg("cycling", z2: 3600), leg("running", z2: 1200)]),
            zoneSamples: [:], legZoneSamples: [:], ingestVersion: 1)
    }

    /// One number for the session, its legs in proportion to their own scores.
    @Test func anEnteredTSSOnMultisportReachesTheLegs() async throws {
        let brick = brick()
        await store.ingest([brick])
        let row = try #require(store.activity(id: "garmin:1"))
        let computed = row.sportContributions.map(\.tss)
        let total = try #require(row.tss)

        store.overrideTSS(activityId: "garmin:1", tss: 0)
        store.overrideTSS(activityId: "garmin:1", tss: total * 2)
        await store.ingest([brick])
        await store.rescoreAllActivities()
        #expect(row.tss == total * 2)
        for (entered, own) in zip(row.sportContributions.map(\.tss), computed) { #expect(abs(entered - own * 2) < 0.2) }

        store.overrideTSS(activityId: "garmin:1", tss: nil)
        #expect(row.sportContributions.map(\.tss) == computed)
        #expect(row.tss == total)
    }

    /// One distance has no share per discipline: the legs, their sum and the score stay as recorded,
    /// also for a session edited before the edit was refused.
    @Test func aMultisportSessionTakesNoDistance() async throws {
        await store.ingest([brick()])
        let row = try #require(store.activity(id: "garmin:1"))
        let tss = try #require(row.tss)
        store.overrideDistance(activityId: "garmin:1", distanceKm: 25)
        #expect((row.distanceKm, row.tss) == (20, tss))

        row.overridesJSON = #"{"manual_distance_m": 25000}"#
        store.renameActivity(id: "garmin:1", name: "Race")
        #expect((row.name, row.distanceKm, row.tss) == ("Race", 20, tss))
        await store.ingest([brick()])
        #expect((row.name, row.distanceKm, row.tss) == ("Race", 20, tss))
    }

    /// Another zone model re-buckets history as a re-fetch under it would, legs included, moves no
    /// load, and going back restores every number.
    @Test func aZoneModelReachesHistoryAndLeavesTheLoad() async throws {
        defer { UserDefaults.standard.removeObject(forKey: HRZones.storageKey) }
        UserDefaults.standard.removeObject(forKey: HRZones.storageKey)
        store.ingestMetrics([IngestedMetric(metricKey: "lactate_threshold_hr", value: 170, unit: "bpm", source: "manual", date: day)])
        let samples: ZoneSamples = [.heartRate: [(130, 600), (150, 1200), (170, 300)]]
        func hike(_ id: String, multisport: Bool) -> IngestedActivity {
            let leg = WorkoutSegment(offsetSeconds: 0, sourceId: "leg", details: ["sport": "hiking", "duration_minutes": 35])
            return IngestedActivity(
                id: id, source: "garmin", date: day, sport: multisport ? "multi_sport" : "hiking", name: "Hike",
                durationMinutes: 35, distanceKm: 3, detailsJSON: multisport ? "{}" : #"{"sport":"hiking","duration_minutes":35}"#,
                powerCurveJSON: "", paceCurveJSON: "", streamsData: Data(),
                segmentsJSON: multisport ? WorkoutSegments.encode([leg]) : "",
                zoneSamples: multisport ? [:] : samples, legZoneSamples: multisport ? ["leg": samples] : [:], ingestVersion: 1)
        }
        let hikes = [hike("garmin:1", multisport: false), hike("garmin:2", multisport: true)]
        func zones() -> [[Double]?] {
            ["garmin:1", "garmin:2"].map { id in
                store.activity(id: id)?.detailDicts.first.flatMap { ZoneDistribution.zoneSeconds(details: $0, metric: .heartRate) }
            }
        }
        func load() -> [Double?] { ["garmin:1", "garmin:2"].map { store.activity(id: $0)?.tss } }
        await store.ingest(hikes)
        let (before, tss) = (zones(), load())
        #expect(before == [[600, 0, 1200, 0, 300], [600, 0, 1200, 0, 300]])
        #expect(tss.allSatisfy { $0 != nil })

        UserDefaults.standard.set(HRZones(model: .friel).stored, forKey: HRZones.storageKey)
        await store.rebucketHeartRateZones()
        #expect(zones() == [[600, 1200, 0, 0, 300], [600, 1200, 0, 0, 300]])
        #expect(load() == tss)
        await store.rescoreAllActivities()
        await store.ingest(hikes)
        #expect(zones() == [[600, 1200, 0, 0, 300], [600, 1200, 0, 0, 300]])
        #expect(load() == tss)

        UserDefaults.standard.removeObject(forKey: HRZones.storageKey)
        await store.rebucketHeartRateZones()
        #expect(zones() == before)
        #expect(load() == tss)
    }

    @Test func correctedStrengthSetsOutliveARefetch() async throws {
        let recorded: [String: Any] = ["strength": ["exercises": [["exercise_name": "Squat", "sets": [["reps": 5]]]]]]
        await store.ingest([activity("garmin:1", sport: "strength_training", details: recorded, version: 1)])
        store.overrideStrengthSets(activityId: "garmin:1", exercises: [["exercise_name": "Front squat", "sets": [["reps": 8]]]])

        await store.ingest([activity("garmin:1", sport: "strength_training", details: recorded, version: 2)])
        let strength = try #require(store.activity(id: "garmin:1")?.details["strength"] as? [String: Any])
        #expect((strength["exercises"] as? [[String: Any]])?.first?["exercise_name"] as? String == "Front squat")
    }

    /// A plan paired by hand stays one row with its activity, plan and rating intact; undoing
    /// the pairing afterwards takes the re-fetched actuals along.
    @Test func aPairingOutlivesARefetch() async throws {
        store.context.insert(WorkoutRecord(id: "local:p", source: "local", date: day, sport: "running", name: "10 km easy",
                                           isPlanned: true, targetTSS: 60, stepsJSON: #"[{"type":"main"}]"#, notes: "stay in z2"))
        await store.ingest([activity("garmin:1", version: 1)])
        store.linkActual(activityId: "garmin:1", toPlanId: "local:p")
        #expect(store.setWorkoutFeedback(activityId: "local:p", feel: 4, rpe: nil, note: nil))
        #expect(outdated() == ["garmin:1", "garmin:2"])

        await store.ingest([activity("garmin:1", paceCurve: curve, version: 2)])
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

    /// The activity of a deleted plan keeps the id a sync looks for, so it isn't stored twice,
    /// and takes the coach's feedback by the raw id it knows.
    @Test func deletingACompletedPlanKeepsItsActivityOnce() async throws {
        store.context.insert(WorkoutRecord(id: "local:p", source: "local", date: day, sport: "running", name: "Run", isPlanned: true))
        await store.ingest([activity("garmin:1", version: 2)])
        store.linkActual(activityId: "garmin:1", toPlanId: "local:p")
        #expect(store.setWorkoutFeedback(activityId: "1", feel: 4, rpe: nil, note: nil))
        store.deleteScheduledWorkout(id: "local:p")
        #expect(outdated() == ["garmin:2"])
        await store.ingest([activity("garmin:1", version: 2)])
        #expect(store.count == 1)
        let row = try #require(store.activity(id: "garmin:1"))
        #expect(!row.isPlanned && row.details["feel"] as? Int == 4)
    }

    /// The app's own live strength session belongs to no source's re-fetch.
    @Test func aLiveStrengthSessionIsNeverOutdated() async {
        await store.ingest([activity("app:1", sport: "strength", version: 0)])
        #expect(store.oldestOutdatedActivity(source: "garmin", version: 2) == nil)
        await store.ingest([activity("garmin:1", version: 1)])
        #expect(store.oldestOutdatedActivity(source: "garmin", version: 2) == day)
        #expect(store.count == 2)
    }

    /// Garmin and Apple Health runs from before the times were stored are reported, not dropped.
    @Test func aRunWithoutTimesIsNotLoaded() async {
        await store.ingest([activity("garmin:1", version: 1), activity("garmin:2", paceCurve: curve, version: 2),
                      activity("healthkit:1", version: 0), activity("garmin:3", sport: "cycling", version: 2)])
        let result = store.paceCurve(from: day, to: day)
        #expect(result.points.map(\.seconds) == [95.2])
        #expect(result.points.first?.activityId == "garmin:2")
        #expect(result.notLoaded == [.garmin: 1, .appleHealth: 1])
    }

    // MARK: Changes while an ingest waits for its evaluation

    /// Enough heart rate that its evaluation outlasts that of an activity without streams.
    private func slow(_ id: String, version: Int) -> IngestedActivity {
        IngestedActivity(
            id: id, source: "garmin", date: day, sport: "running", name: "Slow", durationMinutes: 600, distanceKm: 100,
            detailsJSON: #"{"sport":"running","distance_km":100}"#, powerCurveJSON: "", paceCurveJSON: "", streamsData: Data(),
            segmentsJSON: "", zoneSamples: [.heartRate: (0..<200_000).map { (value: Double(120 + $0 % 50), seconds: 1) }],
            legZoneSamples: [:], ingestVersion: version)
    }

    @Test func ingestsWriteInTheOrderTheyWereCalled() async {
        let first = Task { await store.ingest([slow("garmin:1", version: 1)]) }
        await Task.yield()
        await store.ingest([activity("garmin:1", version: 2)])
        await first.value
        #expect(store.count == 1 && store.activity(id: "garmin:1")?.ingestVersion == 2)
    }

    @Test func aPlanDeletedMeanwhileLeavesTheActivityOnItsOwn() async throws {
        store.ingestScheduled([IngestedScheduledWorkout(
            id: "local:run", source: "local", date: day, sport: "running", name: "Run", targetDurationMinutes: 60, targetTSS: 60, notes: "")])
        store.setExternalRef(id: "local:run", target: TrainingDataStore.completedRefKey, externalId: "garmin:1")
        let ingest = Task { await store.ingest([slow("garmin:1", version: 1)]) }
        await Task.yield()
        store.deleteScheduledWorkout(id: "local:run")
        #expect(store.activity(id: "garmin:1") == nil)
        await ingest.value
        let row = try #require(store.activity(id: "garmin:1"))
        #expect(store.count == 1 && row.id == "garmin:1" && !row.isPlanned)
    }

    @Test func anEditMadeMeanwhileOutlivesTheIngest() async {
        await store.ingest([activity("garmin:1", version: 1)])
        let ingest = Task { await store.ingest([slow("garmin:1", version: 2)]) }
        await Task.yield()
        store.renameActivity(id: "garmin:1", name: "Threshold test")
        #expect(store.activity(id: "garmin:1")?.ingestVersion == 1)
        await ingest.value
        #expect(store.activity(id: "garmin:1")?.name == "Threshold test" && store.activity(id: "garmin:1")?.ingestVersion == 2)
    }

    @Test func deletingEverythingMeanwhileLeavesNothingBehind() async {
        let ingest = Task { await store.ingest([slow("garmin:1", version: 1)]) }
        await Task.yield()
        store.deleteAllData()
        await ingest.value
        #expect(store.count == 0)
    }

    @Test func aLargeIngestStoresEveryActivityOnce() async {
        let many = (0..<60).map { activity("garmin:\($0)", version: 1) }
        await store.ingest(many)
        await store.ingest(many)
        #expect(store.count == 60)
    }

    @Test func aFinishedPlanIsLinkedWithItsActivity() async {
        store.ingestScheduled([IngestedScheduledWorkout(
            id: "local:gym", source: "local", date: day, sport: "strength", name: "Gym", targetDurationMinutes: 60, targetTSS: nil, notes: "")])
        await store.ingest([activity("app:1", sport: "strength", version: 0)], completing: "local:gym")
        #expect(store.count == 1 && store.scheduledWorkout(id: "local:gym")?.isCompleted == true)
    }
}
