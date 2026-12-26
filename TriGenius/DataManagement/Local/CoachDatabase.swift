import Foundation
import SQLite3
import SwiftData

// MARK: - Coach database
//
// The copy of the training history the coach's `query_training_data` runs SQL on: a few
// readable tables, derived from the store, held in memory as one SQLite image and built
// again when the store changed. The store itself is never opened for a query.
//
// It holds only what the other coach tools report: no GPS track, no place, no recorded
// streams, no settings or credentials. Values are the store's effective ones, so the
// athlete's edits are in them.

/// The tables, and how to run one query on an image of them.
nonisolated struct CoachDatabase: Sendable {

    struct Table {
        let name: String
        /// The column definitions of its CREATE TABLE.
        let definition: String
        /// What the coach has to know beyond the column names.
        let about: String

        var columns: [String] { definition.split(separator: ",").map { String($0.split(separator: " ")[0]) } }
    }

    static let tables = [
        Table(name: "workouts",
              definition: """
              workout_id TEXT, leg INTEGER, date TEXT, start_time TEXT, week_start TEXT, sport TEXT, sport_detail TEXT, \
              name TEXT, duration_min REAL, distance_km REAL, elevation_gain_m REAL, avg_hr REAL, max_hr REAL, \
              tss REAL, tss_basis TEXT, hard_sets INTEGER, strength_points REAL, strength_tss REAL, \
              avg_power_w REAL, normalized_power_w REAL, avg_speed_kmh REAL, avg_pace_s_per_km REAL, \
              normalized_pace_s_per_km REAL, avg_pace_s_per_100m REAL, avg_swolf REAL, avg_cadence REAL, \
              avg_vertical_oscillation_cm REAL, avg_ground_contact_time_ms REAL, avg_stride_length_cm REAL, \
              feel INTEGER, rpe INTEGER, notes TEXT
              """,
              about: "completed workouts, one row each; a triathlon or brick has one row per leg (same workout_id, leg 1, 2, …), so count sessions with COUNT(DISTINCT workout_id). sport is 'running', 'cycling', 'swimming', 'strength' or 'other'; sport_detail is the finer type, such as 'hiking'. week_start is the week's Monday. tss is endurance only. tss_basis says how the load was computed, or 'entered by the athlete'. A strength session has hard_sets and strength_points, or strength_tss when no sets were recorded: never add these to tss. feel 1–5, rpe 1–10."),
        Table(name: "time_in_zone",
              definition: "workout_id TEXT, leg INTEGER, date TEXT, sport TEXT, metric TEXT, zone INTEGER, seconds REAL",
              about: "metric is 'heart_rate', 'power' (cycling) or 'pace' (running); zone 1–5, heart rate on the athlete's own zone model. Always filter one metric."),
        Table(name: "strength_sets",
              definition: "workout_id TEXT, date TEXT, set_number INTEGER, exercise TEXT, reps INTEGER, seconds REAL, weight_kg REAL, hard_set INTEGER, primary_muscles TEXT, secondary_muscles TEXT",
              about: "every recorded set. weight_kg is NULL for bodyweight. hard_set is 0 for warm-ups and stretches. The muscle columns are comma-separated lists such as 'quads,glutes': use LIKE '%quads%'."),
        Table(name: "best_power",
              definition: "workout_id TEXT, date TEXT, duration_s INTEGER, watts REAL",
              about: "each ride's best average power per duration (60, 300, 1200, 3600, …)."),
        Table(name: "best_run_times",
              definition: "workout_id TEXT, date TEXT, distance_m REAL, time_s REAL",
              about: "each run's fastest time per distance: 400, 800, 1000, 1609.344, 2000, 3000, 5000, 10000, 15000, 21097.5, 30000, 42195."),
        Table(name: "metrics",
              definition: "date TEXT, metric TEXT, value REAL, unit TEXT, estimated INTEGER",
              about: "markers and recovery over time; metric takes the keys of get_metric_history. lactate_threshold_speed is in s per km and swim_css_speed in s per 100 m: lower is faster. estimated is 1 where the app calculated the value."),
        Table(name: "daily_fitness",
              definition: "date TEXT, ctl REAL, atl REAL, tsb REAL, endurance_ctl REAL, strength_ctl REAL, endurance_tss REAL, strength_points REAL, strength_tss REAL",
              about: "one row for every day of the last 365. ctl, atl and tsb are endurance and strength together. They start at 0, so the first 6 weeks are too low."),
    ]

    static let maxRows = 200
    /// Of the rows' JSON, about 5,000 tokens.
    static let maxCharacters = 16_000

    /// The serialized SQLite database.
    let image: Data

    // MARK: Query

    /// Runs one SELECT and returns the tool result: columns and rows, or an error the
    /// model can correct its query by.
    @concurrent func query(_ sql: String) async -> String { run(sql) }

    func run(_ sql: String, timeout: Duration = .seconds(2)) -> String {
        // SQLite wants a mutable pointer, but writes nothing through it with READONLY set.
        image.withUnsafeBytes { bytes in
            var db: OpaquePointer?
            defer { sqlite3_close_v2(db) }
            let start = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress)
            guard sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                  sqlite3_deserialize(db, "main", start, Int64(bytes.count), Int64(bytes.count),
                                      UInt32(SQLITE_DESERIALIZE_READONLY)) == SQLITE_OK else {
                return "✗ Error: the training data could not be opened."
            }
            sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
            // Longest value and longest query: a function can't build a huge string.
            sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 100_000)
            sqlite3_set_authorizer(db, { _, action, first, second, _, _ in
                CoachDatabase.authorize(action, first, second)
            }, nil)

            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            var isSingle = true
            let prepared = sql.withCString { text in
                var tail: UnsafePointer<CChar>?
                let code = sqlite3_prepare_v2(db, text, -1, &statement, &tail)
                guard code == SQLITE_OK, let tail, tail.pointee != 0 else { return code }
                // What follows may be white space or a comment, which prepare to nothing.
                var next: OpaquePointer?
                isSingle = sqlite3_prepare_v2(db, tail, -1, &next, nil) == SQLITE_OK && next == nil
                sqlite3_finalize(next)
                return code
            }
            guard isSingle else { return "✗ Error: send one statement only, without anything after it." }
            guard prepared == SQLITE_OK else { return Self.failure(db, prepared, sql) }
            guard let statement, sqlite3_stmt_readonly(statement) != 0 else { return Self.selectOnly }

            var deadline = ContinuousClock.now + timeout
            return withUnsafeMutablePointer(to: &deadline) { deadline in
                sqlite3_progress_handler(db, 10_000, { deadline in
                    ContinuousClock.now > deadline!.assumingMemoryBound(to: ContinuousClock.Instant.self).pointee ? 1 : 0
                }, deadline)
                return Self.rows(of: statement, db, sql)
            }
        }
    }

    private static func rows(of statement: OpaquePointer, _ db: OpaquePointer?, _ sql: String) -> String {
        let columns = (0..<sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
        var rows: [String] = []
        var characters = 0
        var cutOff: String?
        while cutOff == nil {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { return failure(db, code, sql) }
            let row = CompactJSON.encode(columns.indices.map { value(statement, Int32($0)) })
            if rows.count == maxRows {
                cutOff = "Only the first \(maxRows) rows are listed, more match."
            } else if characters + row.count > maxCharacters {
                cutOff = "The result is too long: only the first \(rows.count) rows are listed, more match."
            } else {
                rows.append(row)
                characters += row.count
            }
        }
        var out = "{\"columns\":\(CompactJSON.encode(columns)),\"row_count\":\(rows.count),\"rows\":[\(rows.joined(separator: ","))]"
        if let cutOff {
            out += ",\"cut_off\":\(CompactJSON.encode(cutOff + " Totals over these rows are wrong: aggregate in SQL (GROUP BY), select fewer columns or filter more."))"
        }
        return out + "}"
    }

    private static func value(_ statement: OpaquePointer, _ column: Int32) -> Any {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER: return Int(sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT:
            let number = sqlite3_column_double(statement, column)
            return number.isFinite ? number : NSNull()
        case SQLITE_TEXT: return String(cString: sqlite3_column_text(statement, column))
        default: return NSNull()
        }
    }

    // MARK: Permissions

    /// Reading the tables above and calling a listed function, nothing else. A recursive
    /// query is refused too: it is the one kind of SELECT that needs no data to run forever.
    private static func authorize(_ action: Int32, _ first: UnsafePointer<CChar>?, _ second: UnsafePointer<CChar>?) -> Int32 {
        let isAllowed = switch action {
        case SQLITE_SELECT: true
        // Without a column only the row count is read, such as COUNT(*) over a WITH clause.
        case SQLITE_READ: second.map { $0.pointee == 0 } == true || first.map { tableNames.contains(String(cString: $0)) } == true
        case SQLITE_FUNCTION: second.map { functions.contains(String(cString: $0).lowercased()) } == true
        default: false
        }
        return isAllowed ? SQLITE_OK : SQLITE_DENY
    }

    private static let tableNames = Set(tables.map(\.name))
    private static let functions: Set<String> = [
        "avg", "count", "group_concat", "max", "min", "string_agg", "sum", "total",
        "abs", "ceil", "ceiling", "exp", "floor", "ln", "log", "log10", "log2", "mod", "pi", "pow", "power", "round", "sign", "sqrt", "trunc",
        "coalesce", "ifnull", "iif", "if", "nullif", "typeof",
        "concat", "concat_ws", "format", "glob", "instr", "length", "like", "lower", "ltrim", "printf", "replace", "rtrim",
        "substr", "substring", "trim", "upper",
        "date", "datetime", "julianday", "strftime", "time", "timediff", "unixepoch",
        "cume_dist", "dense_rank", "first_value", "lag", "last_value", "lead", "nth_value", "ntile", "percent_rank", "rank", "row_number",
    ]

    private static let selectOnly =
        "✗ Error: only one SELECT (also WITH … SELECT, not recursive) over these tables is allowed: \(tables.map(\.name).joined(separator: ", "))."

    private static func failure(_ db: OpaquePointer?, _ code: Int32, _ sql: String) -> String {
        let message = String(cString: sqlite3_errmsg(db))
        switch code {
        case SQLITE_AUTH where message.contains("function"):
            return "✗ Error: \(message). Use the usual SQLite aggregate, window, math, text and date functions; today is date('now','localtime')."
        case SQLITE_AUTH: return selectOnly
        case SQLITE_INTERRUPT:
            return "✗ Error: the query took too long and was stopped, there is no result. Filter by date, and join only on workout_id or date."
        default:
            let named = tables.filter { sql.localizedCaseInsensitiveContains($0.name) }
            let schema = named.isEmpty ? "Tables: \(tables.map(\.name).joined(separator: ", "))."
                : named.map { "\($0.name) has the columns \($0.columns.joined(separator: ", "))." }.joined(separator: " ")
            return "✗ Error: \(message). \(schema)"
        }
    }
}

// MARK: - Building

nonisolated extension CoachDatabase {

    /// What the image is built from, read off the store's models on the main actor.
    struct Source: Sendable {
        struct Workout: Sendable {
            let id: String, date: Date, startMinute: Int?, sport: String, name: String
            let durationMinutes: Double, distanceKm: Double, tss: Double?, tssBasis: String?
            let detailsJSON: String, segmentsJSON: String, powerCurveJSON: String, paceCurveJSON: String
        }
        struct Metric: Sendable {
            let key: String, unit: String
            /// Values in `unit`, not as stored.
            let points: [MetricPoint]
        }
        var workouts: [Workout] = []
        var metrics: [Metric] = []
        var fitness: [PMCPoint] = []
        var dailyLoad: [DailyLoad] = []
    }

    /// Nil only when SQLite runs out of memory.
    @concurrent static func build(_ source: Source) async -> CoachDatabase? {
        let perf = Perf.begin("coachDatabase"); defer { Perf.end(perf) }
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return nil }
        for table in tables { sqlite3_exec(db, "CREATE TABLE \(table.name) (\(table.definition))", nil, nil, nil) }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        let inserts = Dictionary(uniqueKeysWithValues: tables.map { ($0.name, Insert($0, db)) })
        func add(_ table: String, _ row: [String: Any]) { inserts[table]?.add(row) }

        for workout in source.workouts { Self.add(workout, add) }
        for metric in source.metrics {
            for point in metric.points {
                add("metrics", ["date": ymd(point.date), "metric": metric.key, "value": point.value, "unit": metric.unit,
                                "estimated": point.isEstimated ? 1 : 0])
            }
        }
        let load = Dictionary(source.dailyLoad.map { (ymd($0.date), $0.load) }) { $1 }
        for day in source.fitness {
            let date = ymd(day.date), load = load[date] ?? .init()
            add("daily_fitness", ["date": date, "ctl": day.ctl, "atl": day.atl, "tsb": day.tsb,
                                  "endurance_ctl": day.endurance.ctl, "strength_ctl": day.strength.ctl, "endurance_tss": load.tss,
                                  "strength_points": load.strengthPoints, "strength_tss": load.strengthTSS + load.enteredStrengthTSS])
        }
        for insert in inserts.values { insert.finalize() }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)

        var size: Int64 = 0
        guard let bytes = sqlite3_serialize(db, "main", &size, 0) else { return nil }
        return CoachDatabase(image: Data(bytesNoCopy: bytes, count: Int(size), deallocator: .custom { pointer, _ in sqlite3_free(pointer) }))
    }

    private static func ymd(_ date: Date) -> String { DateFormatter.ymd.string(from: date) }

    /// One workout's rows in every table, a multisport session's per leg.
    private static func add(_ workout: Source.Workout, _ add: (String, [String: Any]) -> Void) {
        let details = workout.detailsJSON.jsonObject ?? [:]
        let base: [String: Any] = ["workout_id": workout.id, "date": ymd(workout.date)]
        func row(_ values: [String: Any?]) -> [String: Any] { base.merging(values.compactMapValues { $0 }) { $1 } }

        let session: [String: Any?] = [
            "week_start": ymd(TrainingVolume.weekStart(of: workout.date)), "name": workout.name,
            "feel": Coerce.int(details["feel"]), "rpe": Coerce.int(details["rpe"]), "notes": details["notes"] as? String,
        ]
        func addPart(_ leg: Int, sport: String, details: [String: Any], startMinute: Int?,
                     minutes: Double, km: Double, load: [String: Any?]) {
            let family = SportFamily(sportKey: sport)
            func number(_ section: String, _ key: String) -> Double? { Coerce.double((details[section] as? [String: Any])?[key]) }
            func pace(_ section: String, _ key: String) -> Int? {
                ((details[section] as? [String: Any])?[key] as? String).flatMap(MMSS.parse)
            }
            let part: [String: Any?] = [
                "leg": leg, "sport": family.coachName, "sport_detail": sport.lowercased(),
                "start_time": startMinute.map { MinuteOfDay.format($0 % 1440) },
                "duration_min": minutes, "distance_km": km > 0 && family != .strength ? km : nil,
                "elevation_gain_m": Coerce.double(details["elevation_gain_m"]),
                "avg_hr": Coerce.double(details["avg_hr"]), "max_hr": Coerce.double(details["max_hr"]),
                "avg_power_w": number("cycling", "avg_power_w") ?? number("running", "avg_power_w"),
                "normalized_power_w": number("cycling", "normalized_power_w"),
                "avg_speed_kmh": number("cycling", "avg_speed_kmh"),
                "avg_pace_s_per_km": pace("running", "avg_pace_min_km"),
                "normalized_pace_s_per_km": number("running", "normalized_pace_s_per_km"),
                "avg_pace_s_per_100m": pace("swimming", "avg_pace_per_100m"),
                "avg_swolf": number("swimming", "avg_swolf"),
                "avg_cadence": number("cycling", "avg_cadence_rpm") ?? number("running", "avg_cadence_spm"),
                "avg_vertical_oscillation_cm": number("running", "avg_vertical_oscillation_cm"),
                "avg_ground_contact_time_ms": number("running", "avg_ground_contact_time_ms"),
                "avg_stride_length_cm": number("running", "avg_stride_length_cm"),
            ]
            add("workouts", row(session.merging(part) { $1 }.merging(load) { $1 }))
            for metric in ZoneMetric.allCases {
                let path = metric.detailsPath
                let section = path.section.map { details[$0] as? [String: Any] ?? [:] } ?? details
                guard let zones = section[path.seconds] as? [String: Any] else { continue }
                for zone in 1...5 {
                    guard let seconds = Coerce.double(zones["z\(zone)"]) else { continue }
                    add("time_in_zone", row(["leg": leg, "sport": family.coachName, "zone": zone, "seconds": seconds,
                                             "metric": metric == .heartRate ? "heart_rate" : metric.rawValue]))
                }
            }
        }

        let legs = WorkoutSegments.decode(workout.segmentsJSON)
        if legs.isEmpty {
            var load: [String: Any?] = ["tss_basis": workout.tssBasis]
            if SportFamily(sportKey: workout.sport) == .strength {
                let sets = StrengthSets.rows(performed: (details["strength"] as? [String: Any])?["exercises"] as? [[String: Any]] ?? [])
                if sets.isEmpty {
                    load["strength_tss"] = workout.tss
                } else {
                    let hard = StrengthPoints.hardSets(sets)
                    load = ["hard_sets": hard.count, "strength_points": StrengthPoints.load(tss: 0, strengthSets: sets).strengthPoints]
                    addSets(sets, hard: Set(hard)) { add("strength_sets", row($0)) }
                }
            } else {
                load["tss"] = workout.tss
            }
            addPart(1, sport: workout.sport, details: details, startMinute: workout.startMinute,
                    minutes: workout.durationMinutes, km: workout.distanceKm, load: load)
        }
        for (index, leg) in legs.enumerated() {
            addPart(index + 1, sport: leg.sport, details: leg.details,
                    startMinute: workout.startMinute.map { $0 + Int(leg.offsetSeconds / 60) },
                    minutes: leg.durationMinutes, km: leg.distanceKm, load: ["tss": leg.tss, "tss_basis": leg.tssBasis])
        }
        for (seconds, watts) in PowerCurve.decode(workout.powerCurveJSON) {
            add("best_power", row(["duration_s": seconds, "watts": watts]))
        }
        for best in PaceCurve.decode(workout.paceCurveJSON)?.best ?? [] where PaceCurve.shown.contains(best.meters) {
            add("best_run_times", row(["distance_m": best.meters, "time_s": best.seconds]))
        }
    }

    /// Whether a set is hard depends only on its values and its session, so equal sets
    /// share the answer.
    private static func addSets(_ sets: [StrengthSets.SetRow], hard: Set<StrengthSets.SetRow>, _ add: ([String: Any?]) -> Void) {
        func list(_ muscles: [GarminMuscle]?) -> String? { muscles?.map { $0.rawValue.lowercased() }.joined(separator: ",") }
        for (index, set) in sets.enumerated() {
            let worked = set.workedMuscles
            add(["set_number": index + 1, "exercise": set.title, "reps": set.reps, "seconds": set.seconds, "weight_kg": set.weightKg,
                 "hard_set": hard.contains(set) ? 1 : 0,
                 "primary_muscles": list(worked?.primary), "secondary_muscles": list(worked?.secondary)])
        }
    }

    /// One table's prepared INSERT.
    private struct Insert {
        private let columns: [String]
        private let statement: OpaquePointer?

        init(_ table: Table, _ db: OpaquePointer?) {
            columns = table.columns
            var statement: OpaquePointer?
            let marks = columns.map { _ in "?" }.joined(separator: ",")
            sqlite3_prepare_v2(db, "INSERT INTO \(table.name) VALUES (\(marks))", -1, &statement, nil)
            self.statement = statement
        }

        func add(_ row: [String: Any]) {
            assert(Set(row.keys).isSubset(of: columns), "unknown column in \(row.keys)")
            for (index, column) in columns.enumerated() {
                let position = Int32(index + 1)
                switch row[column] {
                case let text as String: sqlite3_bind_text(statement, position, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                case let whole as Int: sqlite3_bind_int64(statement, position, Int64(whole))
                case let number as Double: sqlite3_bind_double(statement, position, number)
                default: sqlite3_bind_null(statement, position)
                }
            }
            sqlite3_step(statement)
            sqlite3_reset(statement)
        }

        func finalize() { sqlite3_finalize(statement) }
    }
}

// MARK: - Keeping it current

extension TrainingDataStore {

    /// The coach database of the store as it is now: the last one while nothing changed and
    /// the day is the same, else a new one.
    func coachDatabase() async -> CoachDatabase? {
        let state = state()
        if let built = builtCoachDatabase, built.state == state { return await built.task.value }
        let task = Task { await CoachDatabase.build(coachDatabaseSource()) }
        builtCoachDatabase = (state, task)
        return await task.value
    }

    /// What a value built from the store is current for: its writes and the day.
    struct StoreState: Equatable {
        let revision: Int
        let day: Date
    }

    func state(on day: Date = .now) -> StoreState {
        StoreState(revision: revision, day: Calendar.current.startOfDay(for: day))
    }

    private func coachDatabaseSource() async -> CoachDatabase.Source {
        var descriptor = FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isCompleted }, sortBy: [SortDescriptor(\.date)])
        descriptor.propertiesToFetch = [\.id, \.date, \.startMinute, \.sport, \.name, \.durationMinutes, \.distanceKm, \.tss, \.tssBasis,
                                        \.detailsJSON, \.segmentsJSON, \.powerCurveJSON, \.paceCurveJSON]
        let pmc = PMCEngine.current(store: self, forecastDays: 0)
        var source = CoachDatabase.Source(
            workouts: ((try? context.fetch(descriptor)) ?? []).map {
                .init(id: $0.id, date: $0.date, startMinute: $0.startMinute, sport: $0.sport, name: $0.name,
                      durationMinutes: $0.durationMinutes, distanceKm: $0.distanceKm, tss: $0.tss, tssBasis: $0.tssBasis,
                      detailsJSON: $0.detailsJSON, segmentsJSON: $0.segmentsJSON,
                      powerCurveJSON: $0.powerCurveJSON, paceCurveJSON: $0.paceCurveJSON)
            },
            fitness: pmc.points, dailyLoad: pmc.dailyLoad)
        for metric in PerformanceMetric.all {
            var points = await metricHistory(metric.key)
            if let meters = metric.paceDistanceM {
                points = points.filter { $0.value > 0 }.map {
                    MetricPoint(date: $0.date, value: meters / $0.value, isEstimated: $0.isEstimated)
                }
            }
            let unit = metric.paceDistanceM.map { $0 == 1000 ? "s/km" : "s/100m" } ?? metric.unit
            source.metrics.append(.init(key: metric.key, unit: unit, points: points))
        }
        return source
    }
}
