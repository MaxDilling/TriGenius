import Foundation

// MARK: - Data query tool
//
// The coach's free question to the training history: one read-only SELECT over the tables
// of `CoachDatabase`, for what no fixed tool answers.

@MainActor
final class DataQueryToolHandler: CoachToolHandler {

    /// Part of the description; the tests run each.
    nonisolated static let examples = [
        "SELECT week_start, sport, COUNT(*) AS sessions, ROUND(SUM(duration_min) / 60, 1) AS hours, ROUND(SUM(tss)) AS tss FROM workouts WHERE date >= date('now', 'localtime', '-84 days') GROUP BY week_start, sport ORDER BY week_start",
        "SELECT substr(date, 1, 7) AS month, COUNT(*) AS runs, ROUND(AVG(avg_hr)) AS avg_hr FROM workouts WHERE sport = 'running' AND avg_pace_s_per_km BETWEEN 330 AND 360 GROUP BY month ORDER BY month",
        "SELECT CASE WHEN m.value < 7 THEN 'under 7 h' ELSE '7 h or more' END AS sleep, COUNT(*) AS workouts, ROUND(AVG(w.rpe), 1) AS avg_rpe FROM workouts w JOIN metrics m ON m.date = w.date AND m.metric = 'sleep_duration_h' WHERE w.rpe IS NOT NULL GROUP BY sleep",
    ]

    let definitions = [
        ToolDefinition(
            name: "query_training_data",
            description: """
            Run ONE read-only SQLite SELECT on the athlete's completed training and body data. Use it only for questions no other tool answers: comparisons, totals and averages over many workouts, trends per month, links between two kinds of data (sleep and RPE, pace and heart rate). Use the other tools for everything they cover: a list of workouts or anything planned = get_workouts, one workout = analyze_workout, best times = get_pace_curve, best power = get_power_curve, one marker over time = get_metric_history, current load, ramp and sets per muscle = get_training_load.
            TABLES
            \(CoachDatabase.tables.map { "\($0.name)(\($0.columns.joined(separator: ", "))): \($0.about)" }.joined(separator: "\n"))
            RULES
            - Dates are text 'YYYY-MM-DD'. Today is date('now','localtime').
            - NULL means not recorded: say so, never treat it as 0. AVG and SUM skip NULL; also select COUNT of the column to see how many values an average rests on.
            - Average pace over several runs = SUM(duration_min) * 60 / SUM(distance_km), not AVG of the paces. Tell the athlete paces as m:ss.
            - At most \(CoachDatabase.maxRows) rows come back. Let SQL do the arithmetic (SUM, AVG, GROUP BY) instead of adding up rows yourself. `cut_off` in the result means rows are missing.
            - After an error, correct the query and call again. A link between two numbers is not proof of a cause.
            EXAMPLES
            \(examples.joined(separator: "\n"))
            """,
            parameters: [
                "type": "object",
                "properties": [
                    "sql": ["type": "string", "description": "One SQLite SELECT statement (WITH is allowed, not recursive)."]
                ],
                "required": ["sql"]
            ]
        )
    ]

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard let sql = Coerce.string(arguments["sql"]), !sql.isEmpty else {
            return "✗ Error: sql is required."
        }
        guard let database = await TrainingDataStore.shared.coachDatabase() else {
            return "✗ Error: the training data could not be read."
        }
        return await database.query(sql)
    }
}
