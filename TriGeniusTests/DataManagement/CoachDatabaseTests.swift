import Foundation
import SwiftData
import Testing
@testable import TriGenius

/// The coach's SQL sees the app's own numbers, nothing private, and can do nothing but read.
@MainActor
final class CoachDatabaseTests {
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

    private func add(_ id: String, _ offset: Int, _ sport: String, minutes: Double, km: Double = 0, tss: Double?,
                     details: [String: Any] = [:], legs: [WorkoutSegment] = [], paceCurve: String = "", powerCurve: String = "") {
        store.context.insert(WorkoutRecord(
            id: id, source: "garmin", date: day(offset), sport: sport, name: "Workout \(id)", startMinute: 450, isCompleted: true,
            durationMinutes: minutes, distanceKm: km, tss: tss, tssBasis: "test",
            detailsJSON: String(compactJSON: details.merging(["sport": sport]) { $1 }),
            powerCurveJSON: powerCurve, paceCurveJSON: paceCurve, segmentsJSON: WorkoutSegments.encode(legs)))
    }

    /// Two runs, a ride, a brick, strength with and without sets.
    private func fill() {
        add("garmin:1", -9, "running", minutes: 50, km: 10, tss: 60,
            details: ["avg_hr": 150, "location": "Munich", "latitude": 48.1, "feel": 4, "rpe": 6, "calories": 700,
                      "hr_zones_seconds": ["z1": 600, "z2": 2400],
                      "running": ["avg_pace_min_km": "5:00", "avg_cadence_spm": 172]],
            paceCurve: #"{"best":[{"m":400,"s":95.2},{"m":500,"s":120},{"m":5000,"s":1480}]}"#)
        add("garmin:2", -2, "trail_running", minutes: 60, km: 10, tss: 80, details: ["running": ["avg_pace_min_km": "6:00"]])
        add("garmin:3", -2, "Cycling", minutes: 90, km: 45.5, tss: 95.5,
            details: ["cycling": ["avg_power_w": 180, "normalized_power_w": 205]], powerCurve: "[[60,350],[1200,240.5]]")
        add("garmin:4", -1, "multi_sport", minutes: 81, km: 25, tss: 70, details: ["feel": 5], legs: [
            WorkoutSegment(offsetSeconds: 0, tss: 40, details: ["sport": "cycling", "duration_minutes": 50, "distance_km": 20]),
            WorkoutSegment(offsetSeconds: 3000, details: ["sport": "transition", "duration_minutes": 1]),
            WorkoutSegment(offsetSeconds: 3060, tss: 30, details: ["sport": "running", "duration_minutes": 30, "distance_km": 5]),
        ])
        let sets: [[String: Any]] = [["reps": 5, "weight_kg": 40], ["reps": 5, "weight_kg": 100], ["reps": 5, "weight_kg": 100]]
        add("garmin:5", -3, "strength_training", minutes: 45, tss: 20,
            details: ["strength": ["exercises": [["exercise_name": "Squat", "sets": sets]]]])
        add("garmin:6", -4, "Strength", minutes: 40, tss: 33)
        store.ingestMetrics([IngestedMetric(metricKey: "sleep_duration_h", value: 6.5, unit: "h", source: "garmin", date: day(-9))])
    }

    private func rows(_ sql: String) async throws -> [[Any]] {
        let result = try #require(await store.coachDatabase()).run(sql)
        let object = try #require(result.jsonObject, "\(result)")
        return try #require(object["rows"] as? [[Any]])
    }

    private func number(_ sql: String) async throws -> Double {
        try #require(Coerce.double(try await rows(sql).first?.first))
    }

    // MARK: Same numbers as the app

    @Test func weeklyTotalsMatchTheStatistics() async throws {
        fill()
        for week in TrainingVolume.weeklyBuckets(records: store.activities()) {
            for family in SportFamily.allCases {
                let filter = "FROM workouts WHERE week_start = '\(DateFormatter.ymd.string(from: week.weekStart))' AND sport = '\(family.coachName)'"
                let totals = week.totals(for: family)
                #expect(try await number("SELECT COUNT(*) \(filter)") == Double(totals.sessions))
                #expect(try await number("SELECT TOTAL(tss) \(filter)") == totals.load.tss)
                #expect(try await number("SELECT TOTAL(strength_points) \(filter)") == totals.load.strengthPoints)
                #expect(try await number("SELECT TOTAL(strength_tss) \(filter)") == totals.load.strengthTSS)
                #expect(try await number("SELECT TOTAL(duration_min) \(filter)") == totals.durationMinutes)
                #expect(try await number("SELECT TOTAL(distance_km) \(filter)") == totals.distanceKm)
            }
        }
    }

    @Test func fitnessMatchesThePMC() async throws {
        fill()
        let last = try #require(PMCEngine.current(store: store).snapshot)
        let row = try #require(try await rows("SELECT date, ctl, atl, tsb, strength_ctl FROM daily_fitness ORDER BY date DESC LIMIT 1").first)
        #expect(row[0] as? String == DateFormatter.ymd.string(from: today))
        for (value, expected) in zip(row.dropFirst(), [last.ctl, last.atl, last.tsb, last.strength.ctl]) {
            #expect(abs(try #require(Coerce.double(value)) - expected) <= 0.005)
        }
    }

    @Test func oneWorkoutReadsAsTheAppShowsIt() async throws {
        fill()
        let row = try #require(try await rows("SELECT avg_hr, avg_pace_s_per_km, avg_cadence, feel, start_time, notes FROM workouts WHERE workout_id = 'garmin:1'").first)
        #expect(String(compactJSON: row) == #"[150,300,172,4,"07:30",null]"#)
        // The squat at 40 % of the heaviest is a warm-up.
        #expect(try await number("SELECT SUM(hard_set) FROM strength_sets") == 2)
        #expect(try await number("SELECT strength_points FROM workouts WHERE hard_sets = 2") == 6)
        #expect(try await number("SELECT SUM(seconds) FROM time_in_zone WHERE metric = 'heart_rate'") == 3000)
        #expect(try await number("SELECT watts FROM best_power WHERE duration_s = 1200") == 240.5)
        // 500 m is stored, but no distance the app shows.
        #expect(try await number("SELECT COUNT(*) FROM best_run_times") == 2)
        let brick = try await rows("SELECT leg, sport, start_time FROM workouts WHERE workout_id = 'garmin:4' ORDER BY leg")
        #expect(String(compactJSON: brick) == #"[[1,"cycling","07:30"],[2,"other","08:20"],[3,"running","08:21"]]"#)
    }

    @Test func aPaceMarkerIsAPace() async throws {
        store.setManualMetric(key: "lactate_threshold_speed", value: 4, unit: "m_per_s", date: day(-5))
        let row = try #require(try await rows("SELECT value, unit FROM metrics WHERE metric = 'lactate_threshold_speed'").first)
        #expect(String(compactJSON: row) == #"[250,"s/km"]"#)
    }

    @Test func aChangeIsInTheNextQuery() async throws {
        fill()
        #expect(try await number("SELECT COUNT(DISTINCT workout_id) FROM workouts") == 6)
        store.renameActivity(id: "garmin:1", name: "Threshold test")
        #expect(try await number("SELECT COUNT(*) FROM workouts WHERE name = 'Threshold test'") == 1)
        store.deleteTrainingAndATP()
        #expect(try await number("SELECT COUNT(*) FROM workouts") == 0)
    }

    // MARK: Nothing private

    @Test func noPlaceIsInTheDatabase() async throws {
        fill()
        let image = try #require(await store.coachDatabase()).image
        for text in ["Munich", "48.1", "latitude", "longitude", "location", "streams"] {
            #expect(image.range(of: Data(text.utf8)) == nil, "\(text)")
        }
    }

    // MARK: Reading only

    @Test(arguments: [
        "DELETE FROM workouts", "UPDATE workouts SET tss = 0", "INSERT INTO metrics (metric) VALUES ('x')", "DROP TABLE workouts",
        "CREATE TABLE x (a)", "CREATE TEMP TABLE x AS SELECT * FROM workouts", "ATTACH 'x.db' AS x", "VACUUM INTO 'x.db'",
        "PRAGMA query_only", "PRAGMA table_info(workouts)", "SELECT * FROM pragma_table_info('workouts')", "BEGIN",
        "SELECT * FROM sqlite_master", "SELECT load_extension('x')", "SELECT randomblob(10)", "SELECT * FROM json_each('[1]')",
        "SELECT 1; SELECT 2", "SELECT 1; DELETE FROM workouts", "SELECT 1; nonsense", "", "-- nothing",
        "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT COUNT(*) FROM n",
        "WITH n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n) SELECT x FROM n",
        "SELECT printf('%1000000d', 1)",
    ])
    func refuses(_ sql: String) async throws {
        fill()
        let database = try #require(await store.coachDatabase())
        let result = database.run(sql)
        #expect(result.hasPrefix("✗ Error"), "\(result)")
        #expect(database.run("SELECT COUNT(DISTINCT workout_id) FROM workouts").contains("[[6]]"))
    }

    @Test(arguments: DataQueryToolHandler.examples + [
        "SELECT 1;", "SELECT 1 -- one", "SELECT date FROM workouts;\n /* end */ ",
        "WITH w AS (SELECT date FROM workouts) SELECT COUNT(*) FROM w",
        "SELECT date, SUM(tss) OVER (ORDER BY date) FROM workouts w WHERE name LIKE '%Workout%'",
    ])
    func answers(_ sql: String) async throws {
        fill()
        #expect(try await !rows(sql).isEmpty)
    }

    @Test func aWrongColumnNamesTheRightOnes() async throws {
        let result = try #require(await store.coachDatabase()).run("SELECT pace FROM best_run_times")
        #expect(result == "✗ Error: no such column: pace. best_run_times has the columns workout_id, date, distance_m, time_s.")
    }

    @Test func longResultsAreCutOffAndSaySo() async throws {
        for i in 0..<250 { add("garmin:\(i)", -i, "running", minutes: 30, tss: 30, details: ["notes": String(repeating: "a", count: 300)]) }
        try store.context.save()
        let database = try #require(await store.coachDatabase())
        #expect(try await rows("SELECT date FROM workouts").count == CoachDatabase.maxRows)
        #expect(database.run("SELECT date FROM workouts").contains("Only the first 200 rows"))
        #expect(!database.run("SELECT date FROM workouts LIMIT 200").contains("cut_off"))
        let long = database.run("SELECT notes FROM workouts")
        #expect(long.contains("cut_off") && long.count < CoachDatabase.maxCharacters + 500)
        // Four billion combinations.
        let start = ContinuousClock.now
        let runaway = database.run("SELECT COUNT(*) FROM workouts a, workouts b, workouts c, workouts d", timeout: .milliseconds(200))
        #expect(runaway.contains("took too long"))
        #expect(ContinuousClock.now - start < .seconds(2))
    }
}
