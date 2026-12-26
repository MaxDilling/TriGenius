import Foundation

// MARK: - Workout Scheduling Tool Handler (one coach API → active write target)
//
// The single, source-agnostic set of planning tools: schema + argument parsing +
// reply formatting only. The actual writes go through `DataSyncCoordinator`'s plan
// CRUD (`addPlan`/`updatePlan`/`movePlan`/`deletePlan`) — the same path the
// calendar's workout editor uses — which owns the local store (source of truth)
// and the push to the active `WorkoutSyncTarget`.

@MainActor
final class WorkoutSchedulingToolHandler: CoachToolHandler {
    /// The `workout_data` object properties, shared by `add_workouts` and
    /// `modify_workout` (they differ only in which fields are required).
    private static let workoutDataProperties: [String: Any] = [
        "name": ["type": "string", "description": "Workout name."],
        "sport": ["type": "string", "enum": ["running", "cycling", "indoor_cycling", "swimming", "strength", "yoga", "cardio", "other"], "description": "Workout sport. indoor_cycling is a trainer session."],
        "duration_minutes": ["type": "integer", "description": "Total duration in minutes (time goal). Give this and/or distance_meters, or explicit steps."],
        "distance_meters": ["type": "number", "description": "Total distance in meters (distance goal)."],
        "pool_length": ["type": "integer", "description": "Pool length in meters for swim workouts (default 50)."],
        "description": ["type": "string", "description": "Workout description."],
        "include_warmup": ["type": "boolean", "description": "Add a warm-up block when no explicit steps are given (default true)."],
        "include_cooldown": ["type": "boolean", "description": "Add a cool-down block when no explicit steps are given (default true)."],
        "steps": [
            "type": "array",
            "description": "Optional structured workout steps.",
            "items": [
                "type": "object",
                "properties": [
                    "type": ["type": "string", "enum": ["warmup", "interval", "main", "recovery", "rest", "cooldown", "repeat", "exercise"], "description": "Step type. \"exercise\" is strength only and takes exercise_id + sets instead of an extent/target; in a strength session the pause after an exercise is its rest_after, never a \"rest\" step."],
                    "duration_seconds": ["type": "integer", "description": "Step duration in seconds."],
                    "distance_meters": ["type": "number", "description": "Step distance in meters."],
                    "end_condition": ["type": "string", "enum": ["time", "distance", "lap_button", "fixed_rest"], "description": "How the step ends."],
                    "stroke": ["type": "string", "enum": ["free", "breaststroke", "backstroke", "butterfly", "any_stroke", "drill", "im"], "description": "Swim stroke for swimming steps."],
                    "repeat_count": ["type": "integer", "description": "Iterations for repeat blocks (default 4)."],
                    "repeat_steps": [
                        "type": "array",
                        "description": "Child steps inside a repeat block.",
                        "items": [
                            "type": "object",
                            "properties": [
                                "type": ["type": "string", "description": "Child step type (\"exercise\" inside a strength circuit)."],
                                "distance_meters": ["type": "number", "description": "Child step distance in meters."],
                                "duration_seconds": ["type": "integer", "description": "Child step duration in seconds."],
                                "stroke": ["type": "string", "description": "Child step swim stroke."],
                                "exercise_id": ["type": "string", "description": "Strength circuit: the exercise, from get_exercises."],
                                "load": ["type": "string", "enum": ["auto", "fixed"], "description": "Strength circuit: as the top-level load."],
                                "note": ["type": "string", "description": "Strength circuit: as the top-level note."],
                                "target_type": ["type": "string", "description": "Child step intensity target type."],
                                "target_low": ["type": "number", "description": "Child step single target value."],
                                "target_percent": ["type": "number", "description": "Child step target as % of the athlete's threshold, as the top-level target_percent."],
                                "sets": ["type": "array", "description": "Strength circuit: usually one entry — the block's repeat_count is the round count.", "items": ["type": "object"]]
                            ]
                        ]
                    ],
                    "skip_last_rest": ["type": "boolean", "description": "Skip the last rest in a repeat block."],
                    "exercise_id": ["type": "string", "description": "Strength: the exercise, from get_exercises. Use exercise_name instead only for something the library doesn't have."],
                    "exercise_name": ["type": "string", "description": "Strength: name of an exercise outside the library (no tissue mapping, no watch guidance)."],
                    "load": ["type": "string", "enum": ["auto", "fixed"], "description": "Strength: \"auto\" lets the app set this exercise's weight from the athlete's last sessions (reps against target, set ratings) 4 days before the session — weight_kg is then only the start. Default fixed. Use auto for a routine that repeats."],
                    "note": ["type": "string", "description": "Strength: the athlete's short note on this exercise, e.g. \"seat 4\" or \"narrow grip\", shown while they do it and sent to a Garmin watch. When you resend steps, copy an existing note unchanged. Write one only when the athlete gives you the information; never use it for sets, reps or weight."],
                    "sets": [
                        "type": "array",
                        "description": "Strength: one entry per set, in order. Uniform sets repeat the same entry.",
                        "items": [
                            "type": "object",
                            "properties": [
                                "reps": ["type": "integer", "description": "Repetitions in this set."],
                                "duration_seconds": ["type": "integer", "description": "Hold time instead of reps (plank, carry)."],
                                "weight_kg": ["type": "number", "description": "Load in kg. Omit for bodyweight. On a bodyweight exercise (pull_up, chin_up, dip) a negative value is assistance: -20 = a band or machine takes 20 kg off. Never invent one — read the athlete's last working weight from get_workouts."],
                                "rest_seconds": ["type": "integer", "description": "Rest after this set."],
                                "rest_until_lap": ["type": "boolean", "description": "Rest after this set until the athlete presses lap, instead of rest_seconds."]
                            ]
                        ]
                    ],
                    "rest_after": ["type": "string", "enum": ["lap_button", "timed", "none"], "description": "Strength: the pause after this exercise. Omit for the default lap_button (rest until the athlete presses lap). timed needs rest_after_seconds; none only for a superset."],
                    "rest_after_seconds": ["type": "integer", "description": "Strength: length of a timed rest_after."],
                    "rest_between_rounds_seconds": ["type": "integer", "description": "Strength: rest between rounds of a circuit (a repeat block of exercise steps)."],
                    "target_type": ["type": "string", "enum": ["no_target", "heart_rate", "power", "pace", "speed", "cadence"], "description": "Intensity target type (units/bands in read_knowledge('workouts') §3)."],
                    "target_low": ["type": "number", "description": "Single target value; the app auto-expands it into a band."],
                    "target_percent": ["type": "number", "description": "Instead of target_low: the target as % of the athlete's threshold for target_type — pace: LT pace (swim: CSS), power: FTP, heart_rate: LTHR; 105 pace is 5 % faster than threshold. The app sets the value from the threshold current 4 days before the session. Use it for a routine that repeats."],
                    "target_high": ["type": "number", "description": "Optional explicit upper bound (overrides the auto band)."]
                ]
            ]
        ]
    ]

    /// Emits a chat card for every successful plan mutation — the chat renders
    /// it inline, so the model doesn't restate the workout in prose. Calendar
    /// editor mutations bypass this handler and never emit cards.
    private let onCard: (ChatCard) -> Void

    init(onCard: @escaping (ChatCard) -> Void) {
        self.onCard = onCard
    }

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "get_exercises",
                description: "The strength exercise library: the `exercise_id`s add_workouts accepts, each with the tissue groups it loads, already limited to the athlete's equipment and without the areas they work around. Filter by `group` (one tissue group) and/or `equipment` to plan around what the athlete has. Returns one line per exercise, `exercise_id — loads + also loads · timed`, under [equipment] headers unless filtered by equipment. Call it before writing a strength session and use the ids exactly as listed.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "group": ["type": "string", "enum": TissueGroup.allCases.map(\.rawValue), "description": "Only exercises loading this tissue group (primary or secondary)."],
                        "equipment": ["type": "string", "enum": Exercise.Equipment.allCases.map(\.rawValue), "description": "Only exercises needing this equipment."]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "get_workouts",
                description: "List the athlete's workouts, lean and TSS-focused. `status` selects what comes back: \"completed\" (finished activities, each with its `tss` and how it was derived `tss_basis`; a strength session with recorded sets has `hard_sets` and `strength_points` instead, which are not TSS; one without recorded sets keeps its heart-rate `tss` with `fitness_part: \"strength\"`: it counts in the strength part of Fitness, not as endurance), \"planned\" (open, editable sessions — each carries a ready-to-reuse `workout_data`), or \"all\" (both). Every row has a `workout_id` — the id modify_workout / move_workout / delete_workout / log_workout_feedback need. A planned row with a `race_event_id` is a race from the season plan, with its `expected_tss` and `expected_minutes`: it cannot be modified, moved or deleted here — change it with set_atp_event. A planned row with `adaptive_suggestion: true` is a Garmin Coach suggestion: Garmin re-plans it daily around the athlete's own workouts, so it is never a conflict — schedule what the athlete needs on any day; it cannot be modified, moved or deleted. A planned row with `deload: \"pending\"` still shows the full session; the app makes it lighter 4 days before its date. `deload: \"applied\"` means it is already the lighter version. A completed row whose `deload` starts with \"applied\" was done in that lighter version: never take its sets, weights, duration or load as the base for progression, use the last completed row without `deload`. `tissue_impact` is the sentence the app computed on which muscle groups the session loads: quote it, never write your own. Optional `sport` filter and `start_date`/`end_date` range (defaults: completed → last 14 days, planned → next 28). `detailed: true` adds the per-lap/interval breakdown for completed workouts (capped to 5 rows). (For the athlete's real-world busy/free time, use read_calendar_availability instead.)",
                parameters: [
                    "type": "object",
                    "properties": [
                        "status": ["type": "string", "enum": ["completed", "planned", "all"], "description": "Which workouts to return. Default \"all\"."],
                        "sport": ["type": "string", "enum": ["running", "cycling", "swimming", "strength"], "description": "Optional sport filter."],
                        "start_date": ["type": "string", "description": "Start date in YYYY-MM-DD format (optional)."],
                        "end_date": ["type": "string", "description": "End date in YYYY-MM-DD format (optional)."],
                        "limit": ["type": "integer", "description": "Max rows per section. Default 20; forced to 5 when detailed."],
                        "detailed": ["type": "boolean", "description": "Include the per-lap breakdown of completed workouts (default false)."]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "get_templates",
                description: "The athlete's workout library: sessions saved as templates. One line per template, `template_id — name · sport · exercise_ids (strength; * = auto weight) or duration`, then `repeats:` and its rule when the template repeats. Call it before writing a session: when a template fits, schedule it with schedule_template instead of writing a new workout or copying an old one.",
                parameters: ["type": "object", "properties": [:], "required": []]
            ),
            ToolDefinition(
                name: "schedule_template",
                description: "Schedule a library template (template_id from get_templates) on one or more single dates. For a session that repeats every week or every few weeks use repeat_template instead. Its automatic values (load auto, target_percent) are set 4 days before each session, and only then is it sent to the watch; later edits of the template reach every session not set yet.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "template_id": ["type": "string", "description": "Template ID from get_templates."],
                        "dates": ["type": "array", "items": ["type": "string"], "description": "Target dates in YYYY-MM-DD format."],
                        "deload": ["type": "boolean", "description": "Omit it (default): the app makes a session lighter when its date is in a recovery week of the season plan. true = lighter on these dates although it is no recovery week. false = full session on these dates although it is one, e.g. for a test. It applies to every date of this call: for dates that differ, call the tool again."]
                    ],
                    "required": ["template_id", "dates"]
                ]
            ),
            ToolDefinition(
                name: "repeat_template",
                description: "Make a library template (template_id from get_templates) repeat on fixed weekdays, or change how it repeats. The app then plans its sessions 4 weeks ahead on its own: never also schedule them with schedule_template or add_workouts. Send the complete rule every time: it replaces the old one, and planned sessions that no longer fit it are deleted. If the template already repeats, ask the athlete before you change the rule. End it either with until or with count, never both; omit both to repeat with no end.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "template_id": ["type": "string", "description": "Template ID from get_templates."],
                        "weekdays": ["type": "array", "items": ["type": "string", "enum": Self.weekdayTokens], "description": "The weekdays it repeats on, e.g. [\"tue\"] or [\"mon\", \"thu\"]."],
                        "interval_weeks": ["type": "integer", "description": "1 = every week (default), 2 = every second week, up to 4."],
                        "start_date": ["type": "string", "description": "First day in YYYY-MM-DD format. Default today. Ignored when the template already repeats."],
                        "start_time": ["type": "string", "description": "Time of day as HH:MM, e.g. \"18:00\". Omit when there is no fixed time."],
                        "until": ["type": "string", "description": "Last possible day in YYYY-MM-DD format."],
                        "count": ["type": "integer", "description": "Total number of sessions, e.g. 6 for a block of six. Sessions already done in the block are included."]
                    ],
                    "required": ["template_id", "weekdays"]
                ]
            ),
            ToolDefinition(
                name: "stop_repeating_template",
                description: "End a repeating template: deletes its open planned sessions from today on. The template stays in the library. Only when the athlete asks to end the series; to drop ONE session use delete_workout.",
                parameters: [
                    "type": "object",
                    "properties": ["template_id": ["type": "string", "description": "Template ID from get_templates."]],
                    "required": ["template_id"]
                ]
            ),
            ToolDefinition(
                name: "save_template",
                description: "Create a library template, or change one (template_id from get_templates). Same workout_data as add_workouts, without a date; for a session that repeats, give strength exercises load auto and endurance targets as target_percent, so each session gets current values. A change merges top-level fields into the template (include `steps` to replace its structure) and reaches every planned session from it not set yet. It does not reach a session the athlete changed on its own. Save one when the athlete asks, or when a session will repeat (a weekly gym routine), then call repeat_template.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "template_id": ["type": "string", "description": "Template to change. Omit to create a new one."],
                        "workout_data": [
                            "type": "object",
                            "description": "Workout definition object. A new template needs name and sport.",
                            "properties": Self.workoutDataProperties,
                            "required": []
                        ]
                    ],
                    "required": ["workout_data"]
                ]
            ),
            ToolDefinition(
                name: "delete_workout",
                description: "Delete a PLANNED workout by its workout_id (from get_workouts, status planned) — locally and from every device/service it was pushed to. Completed activities cannot be deleted. On a row with `recurring: true` it deletes only this date and the series goes on; stop_repeating_template ends the series.",
                parameters: [
                    "type": "object",
                    "properties": ["workout_id": ["type": "string", "description": "Workout ID from get_workouts."]],
                    "required": ["workout_id"]
                ]
            ),
            ToolDefinition(
                name: "add_workouts",
                description: "Create and schedule one or more structured workouts in a single call — one session is a one-element list, a whole week is several. Call read_knowledge('workouts') first for the schema, target units, and conventions. The app fills sensible defaults and widens single-value intensity targets into bands automatically — pass one value per target, don't fake zero-width ranges. Items are scheduled independently; the result reports each one.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "workouts": [
                            "type": "array",
                            "description": "Workouts to create. Each item is one session.",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "workout_data": [
                                        "type": "object",
                                        "description": "Workout definition object. Give duration_minutes and/or distance_meters (or explicit steps).",
                                        "properties": Self.workoutDataProperties,
                                        "required": ["name", "sport"]
                                    ],
                                    "date": ["type": "string", "description": "Target date in YYYY-MM-DD format."],
                                    "deload": ["type": "boolean", "description": "Omit it (default): the app makes this session lighter when its date is in a recovery week of the season plan. true = lighter although it is no recovery week. false = full session although it is one: always false for a test (FTP, CP, threshold), because a shortened test measures nothing."]
                                ],
                                "required": ["workout_data", "date"]
                            ]
                        ]
                    ],
                    "required": ["workouts"]
                ]
            ),
            ToolDefinition(
                name: "move_workout",
                description: "Reschedule a workout to a new date by its ID (from get_workouts). The content is unchanged — use modify_workout to edit content.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "workout_id": ["type": "string", "description": "Workout ID from get_workouts."],
                        "to_date": ["type": "string", "description": "Target date in YYYY-MM-DD format."]
                    ],
                    "required": ["workout_id", "to_date"]
                ]
            ),
            ToolDefinition(
                name: "modify_workout",
                description: "Edit an existing scheduled workout's content in place (name, description, steps, targets, duration). Get the workout_id and its current workout_data from get_workouts first. Provide `steps` in workout_data to replace the structure (targets get banded just like add_workouts); provide only top-level fields (e.g. name/description) to tweak without resending steps. Date changes use move_workout, not this.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "workout_id": ["type": "string", "description": "Workout ID from get_workouts."],
                        "workout_data": [
                            "type": "object",
                            "description": "Fields to change. All optional: include `steps` to replace the structure, or just the top-level fields you want to edit.",
                            "properties": Self.workoutDataProperties,
                            "required": []
                        ]
                    ],
                    "required": ["workout_id", "workout_data"]
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        switch name {
        case "get_exercises":
            return Self.exerciseCatalog(group: arguments["group"] as? String,
                                        equipment: arguments["equipment"] as? String,
                                        profile: .stored)
        case "get_workouts":
            return await DataSyncCoordinator.shared.workouts(
                status: (arguments["status"] as? String) ?? "all",
                sport: arguments["sport"] as? String,
                from: (arguments["start_date"] as? String).flatMap(DateFormatter.ymd.date(from:)),
                to: (arguments["end_date"] as? String).flatMap(DateFormatter.ymd.date(from:)),
                limit: Coerce.int(arguments["limit"]) ?? 20,
                detailed: arguments["detailed"] as? Bool ?? false
            )
        case "get_templates":
            return Self.templateCatalog()
        case "schedule_template":
            return await scheduleTemplate(arguments)
        case "repeat_template":
            return await repeatTemplate(arguments)
        case "stop_repeating_template":
            return await stopRepeating(arguments)
        case "save_template":
            return await saveTemplate(arguments)
        case "add_workouts":
            guard let items = arguments["workouts"] as? [[String: Any]], !items.isEmpty else {
                return "✗ Error: workouts is missing or empty."
            }
            return await addWorkoutsBatch(items)
        case "modify_workout":
            return await modify(arguments)
        case "move_workout":
            return await move(arguments)
        case "delete_workout":
            return await delete(arguments)
        default:
            return "Unknown scheduling tool: \(name)"
        }
    }

    // MARK: - get_exercises

    /// The library as the model needs it, one line per exercise under a one-line
    /// legend: the id add_workouts takes, the groups it loads, and whether a set
    /// is a hold. No names — the id reads as one, and the app shows the real name.
    /// Grouped under an equipment header unless the call already filtered on it.
    /// The athlete's `StrengthProfile` always applies — their equipment, minus
    /// every area they work around — so an excluded exercise never reaches the
    /// model to be planned. Filters are exact enum values (`TissueGroup`, `Exercise.Equipment`) — an
    /// unknown one is an error rather than a near miss, so the model never plans
    /// off a silent substitution.
    static func exerciseCatalog(group: String?, equipment: String?, profile: StrengthProfile) -> String {
        let wanted = group.flatMap(TissueGroup.init(rawValue:))
        let gear = equipment.flatMap(Exercise.Equipment.init(rawValue:))
        if group != nil && wanted == nil { return "✗ Error: unknown group \(group!)." }
        if equipment != nil && gear == nil { return "✗ Error: unknown equipment \(equipment!)." }
        let matches = ExerciseLibrary.all.filter { exercise in
            (wanted == nil || exercise.primaryGroups.contains(wanted!) || exercise.secondaryGroups.contains(wanted!))
                && (gear == nil || exercise.equipment == gear)
                && profile.allows(exercise)
        }
        let scope = profile.summary.map { " and the athlete's strength profile (\($0))" } ?? ""
        guard !matches.isEmpty else { return "No exercises match these filters\(scope)." }
        func line(_ exercise: Exercise) -> String {
            if exercise.category == .stretch { return "\(exercise.id) — stretch" }
            var text = "\(exercise.id) — " + exercise.primaryGroups.map(\.rawValue).joined(separator: ", ")
            if !exercise.secondaryGroups.isEmpty {
                text += " + " + exercise.secondaryGroups.map(\.rawValue).joined(separator: ", ")
            }
            return exercise.isTimeBased ? text + " · timed" : text
        }
        var lines = ["exercise_id — loads + also loads · timed (a hold: its sets take duration_seconds, not reps) · stretch (a timed hold that loads nothing)"]
        if let summary = profile.summary { lines.append("Only what the athlete's strength profile allows (\(summary)).") }
        if gear != nil {
            lines += matches.map(line)
        } else {
            for equipment in Exercise.Equipment.allCases {
                let members = matches.filter { $0.equipment == equipment }
                guard !members.isEmpty else { continue }
                lines.append("[\(equipment.rawValue)]")
                lines += members.map(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Workout library

    /// The library as plain text, one line per template; an auto-load exercise
    /// is starred.
    private static func templateCatalog() -> String {
        let templates = TrainingDataStore.shared.templates()
        guard !templates.isEmpty else { return "The athlete's library has no templates." }
        var lines = ["template_id — name · sport · exercise_ids (* = auto weight) or duration"]
        for template in templates {
            let data = template.workoutData
            let steps = data["steps"] as? [[String: Any]] ?? []
            let auto = StrengthProgression.autoKeys(steps)
            let exercises = StrengthSets.plannedSets(steps)
                .map { ($0.exerciseId ?? $0.title) + ($0.garminKey.map(auto.contains) == true ? "*" : "") }
                .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            let content = exercises.isEmpty ? Coerce.int(data["duration_minutes"]).map { "\($0) min" } : exercises.joined(separator: ", ")
            let repeats = template.recurrence.map { "repeats: \($0.summary())" }
            lines.append("\(template.id) — " + [template.name, template.sport, content, repeats].compactMap { $0 }.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }

    /// Where a written plan went: to the target, held until its automatic
    /// values are set, or kept locally after a failed push.
    private static func destination(_ outcome: PlanWriteOutcome) -> String {
        if let held = outcome.heldUntil {
            return "→ \(outcome.targetName) on \(DateFormatter.ymd.string(from: held))"
        }
        return outcome.pushed ? "→ \(outcome.targetName)" : "saved locally, \(outcome.targetName) push failed: \(outcome.pushMessage)"
    }

    private static func deload(_ arguments: [String: Any]) -> Deload.State {
        (arguments["deload"] as? Bool).map { $0 ? .on : .off } ?? .season
    }

    /// What the app does to a written plan because of a recovery week.
    private static func lighter(_ outcome: PlanWriteOutcome) -> String {
        let plan = TrainingDataStore.shared.scheduledWorkout(id: outcome.planId)
        if plan?.deload == .applied { return ", made lighter by the app" }
        return plan?.awaitsDeload(TrainingDataStore.shared.recoveryWeeks()) == true ? ", the app makes it lighter 4 days before" : ""
    }

    private func scheduleTemplate(_ arguments: [String: Any]) async -> String {
        guard let id = Coerce.string(arguments["template_id"]), let template = TrainingDataStore.shared.template(id: id) else {
            return "✗ No template found for that template_id. List them with get_templates first."
        }
        guard let dates = arguments["dates"] as? [String], !dates.isEmpty else { return "✗ Error: dates is missing or empty." }
        let deload = Self.deload(arguments)
        var lines: [String] = []
        for dateStr in dates {
            guard let date = DateFormatter.ymd.date(from: dateStr) else {
                lines.append("- \(dateStr) — ✗ invalid date (use YYYY-MM-DD)")
                continue
            }
            switch await DataSyncCoordinator.shared.addPlan(workoutData: template.workoutData, date: date,
                                                              templateId: template.id, deload: deload) {
            case .rejected(let errors):
                lines.append("- \(dateStr) — ✗ rejected (implausible): \(errors.joined(separator: "; "))")
            case .success(let outcome):
                onCard(.workout(id: outcome.planId, caption: "Scheduled", undo: .deletePlan(id: outcome.planId)))
                lines.append("- \(dateStr) \(outcome.name) \(Self.destination(outcome))\(Self.lighter(outcome)) [id: \(outcome.planId)]")
            }
        }
        return (["Scheduled '\(template.name)' on \(dates.count) date(s):"] + lines).joined(separator: "\n")
    }

    private static let weekdayTokens = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    private func repeatTemplate(_ arguments: [String: Any]) async -> String {
        guard let id = Coerce.string(arguments["template_id"]), let template = TrainingDataStore.shared.template(id: id) else {
            return "✗ No template found for that template_id. List them with get_templates first."
        }
        let tokens = arguments["weekdays"] as? [String] ?? []
        let weekdays = tokens.compactMap { Self.weekdayTokens.firstIndex(of: $0.lowercased()).map { $0 + 1 } }
        guard !weekdays.isEmpty, weekdays.count == tokens.count else {
            return "✗ Error: weekdays must list at least one of \(Self.weekdayTokens.joined(separator: ", "))."
        }
        let interval = Coerce.int(arguments["interval_weeks"]) ?? 1
        guard (1...4).contains(interval) else { return "✗ Error: interval_weeks must be 1 to 4." }
        let today = DateFormatter.ymd.string(from: .now)
        let start = arguments["start_date"] as? String ?? today
        guard DateFormatter.ymd.date(from: start) != nil, start >= today else { return "✗ Error: start_date must be today or later, as YYYY-MM-DD." }
        var minute: Int?
        if let time = arguments["start_time"] as? String {
            minute = WorkoutRecord.clockMinute(time)
            if minute == nil { return "✗ Error: start_time must be HH:MM." }
        }
        let until = arguments["until"] as? String
        if let until, DateFormatter.ymd.date(from: until) == nil || until < start { return "✗ Error: until must be a day on or after start_date, as YYYY-MM-DD." }
        let count = Coerce.int(arguments["count"])
        if let count, !(2...104).contains(count) { return "✗ Error: count must be 2 to 104." }
        guard until == nil || count == nil else { return "✗ Error: give until or count, not both." }

        let current = template.recurrence
        let edited = Recurrence(weekdays: weekdays, intervalWeeks: interval, start: current?.start ?? start,
                                startMinute: minute, until: until, count: count)
        let rule = current?.changed(to: edited, today: .now, doneToday: TrainingDataStore.shared.isSlotDone(of: template.id)) ?? edited
        guard rule.next(from: .now) != nil else { return "✗ Error: this rule leaves no session from today on." }
        await DataSyncCoordinator.shared.setRecurrence(rule, of: template)

        let rows = TrainingDataStore.shared.seriesRows(templateId: template.id)
            .filter { $0.key >= today && $0.value.isPlanned && !$0.value.isCompleted }.map(\.value).sorted { $0.date < $1.date }
        if let next = rows.first { onCard(.workout(id: next.id, caption: rule.pattern())) }
        return (["✓ '\(template.name)' repeats: \(rule.summary()). The app keeps it planned 4 weeks ahead; planned now:"]
            + rows.map { "- \(DateFormatter.ymd.string(from: $0.date)) [id: \($0.id)]" }).joined(separator: "\n")
    }

    private func stopRepeating(_ arguments: [String: Any]) async -> String {
        guard let id = Coerce.string(arguments["template_id"]), let template = TrainingDataStore.shared.template(id: id) else {
            return "✗ No template found for that template_id. List them with get_templates first."
        }
        guard template.recurrence != nil else { return "✗ '\(template.name)' does not repeat." }
        await DataSyncCoordinator.shared.setRecurrence(nil, of: template)
        return "✓ '\(template.name)' no longer repeats; its open sessions from today on are deleted. The template stays in the library."
    }

    private func saveTemplate(_ arguments: [String: Any]) async -> String {
        guard let raw = arguments["workout_data"] as? [String: Any] else { return "✗ Error: workout_data is required." }
        var existing: WorkoutTemplate?
        if let id = Coerce.string(arguments["template_id"]) {
            existing = TrainingDataStore.shared.template(id: id)
            if existing == nil { return "✗ No template found for that template_id. List them with get_templates first." }
        }
        let template = existing ?? WorkoutTemplate()
        let errors = await DataSyncCoordinator.shared.saveTemplate((existing?.workoutData ?? [:]).merging(raw) { $1 }, replacing: template)
        guard errors.isEmpty else { return "✗ Rejected (implausible): \(errors.joined(separator: "; "))" }
        return "✓ \(existing == nil ? "Saved" : "Updated") template '\(template.name)'. [template_id: \(template.id)]"
    }

    // MARK: - add_workouts

    private func addWorkoutsBatch(_ items: [[String: Any]]) async -> String {
        var lines: [String] = []
        var ok = 0
        for (i, item) in items.enumerated() {
            let dateStr = item["date"] as? String ?? ""
            guard let raw = item["workout_data"] as? [String: Any] else {
                lines.append("- \(dateStr.isEmpty ? "item \(i + 1)" : dateStr) — ✗ missing workout_data")
                continue
            }
            guard let date = DateFormatter.ymd.date(from: dateStr) else {
                lines.append("- \(dateStr) — ✗ invalid date (use YYYY-MM-DD)")
                continue
            }
            switch await DataSyncCoordinator.shared.addPlan(workoutData: raw, date: date, deload: Self.deload(item)) {
            case .rejected(let errors):
                lines.append("- \(dateStr) — ✗ rejected (implausible): \(errors.joined(separator: "; "))")
            case .success(let outcome):
                // The plan exists locally even when the target push failed — card either way.
                onCard(.workout(id: outcome.planId, caption: "Scheduled",
                                undo: .deletePlan(id: outcome.planId)))
                if outcome.pushed || outcome.heldUntil != nil { ok += 1 }
                let suffix = outcome.notes.isEmpty ? "" : " (\(outcome.notes.joined(separator: "; ")))"
                lines.append("- \(dateStr) \(outcome.name) \(Self.destination(outcome))\(Self.lighter(outcome))\(suffix) [id: \(outcome.planId)]")
            }
        }
        let mark = ok == items.count ? "✓ " : ""
        return (["\(mark)Scheduled \(ok)/\(items.count) workouts to \(AppSettings.storedWriteTarget().displayName)."] + lines)
            .joined(separator: "\n")
    }

    /// Why plan CRUD refused `id`, when it names a read-only row; nil otherwise.
    private func readOnlyRefusal(_ id: String) -> String? {
        guard let rec = TrainingDataStore.shared.scheduledWorkout(id: id), rec.isReadOnly else { return nil }
        return rec.isAdaptiveSuggestion
            ? "✗ '\(rec.name)' is a Garmin Coach suggestion and read-only. Garmin re-plans it around the athlete's own workouts — schedule what the athlete needs with add_workouts."
            : "✗ '\(rec.name)' is a race from the season plan — change it with set_atp_event."
    }

    // MARK: - modify_workout

    private func modify(_ arguments: [String: Any]) async -> String {
        guard let workoutId = Coerce.string(arguments["workout_id"]), !workoutId.isEmpty,
              let rawWorkout = arguments["workout_data"] as? [String: Any] else {
            return "✗ Error: workout_id and workout_data are required."
        }
        let before = DataSyncCoordinator.shared.plannedSnapshot(id: workoutId)
        guard let result = await DataSyncCoordinator.shared.updatePlan(id: workoutId, workoutData: rawWorkout) else {
            return readOnlyRefusal(workoutId) ?? "✗ No planned workout found for id \(workoutId). List it with get_workouts first."
        }
        let outcome: PlanWriteOutcome
        switch result {
        case .rejected(let errors):
            return "✗ Rejected (implausible): \(errors.joined(separator: "; "))"
        case .success(let o):
            outcome = o
        }
        // Diff the stored before/after states — not the tool arguments — so the
        // card shows what actually applied after WorkoutNormalizer.
        if let before, let after = DataSyncCoordinator.shared.plannedSnapshot(id: outcome.planId) {
            let changes = WorkoutDiff.changes(before: before.workoutData, after: after.workoutData)
            if !changes.isEmpty {
                onCard(.workoutDiff(id: outcome.planId, name: after.name, caption: "Updated", changes: changes,
                                    undo: .restorePlan(id: outcome.planId,
                                                       workoutDataJSON: WorkoutPayloadBuilder.workoutDataJSON(before.workoutData),
                                                       deload: before.deload)))
            }
        }
        var msg = "✓ Updated '\(outcome.name)' \(Self.destination(outcome)). [id: \(outcome.planId)]"
        if !outcome.notes.isEmpty { msg += "\nℹ️ Applied defaults & adjustments:\n" + outcome.notes.map { "- \($0)" }.joined(separator: "\n") }
        return msg
    }

    // MARK: - move_workout

    private func move(_ arguments: [String: Any]) async -> String {
        guard let workoutId = Coerce.string(arguments["workout_id"]), !workoutId.isEmpty,
              let toDate = arguments["to_date"] as? String, let date = DateFormatter.ymd.date(from: toDate) else {
            return "✗ Error: workout_id and a valid to_date (YYYY-MM-DD) are required."
        }
        let before = DataSyncCoordinator.shared.plannedSnapshot(id: workoutId)
        guard let outcome = await DataSyncCoordinator.shared.movePlan(id: workoutId, to: date) else {
            return readOnlyRefusal(workoutId) ?? "✗ No planned workout found for id \(workoutId)."
        }
        if let before {
            onCard(.workoutDiff(id: outcome.planId, name: outcome.name, caption: "Moved",
                                changes: ["Date: \(cardDate(before.date)) → \(cardDate(date))"],
                                undo: .movePlan(id: outcome.planId, to: before.date)))
        }
        return "✓ Moved '\(outcome.name)' to \(toDate) \(Self.destination(outcome)). [id: \(outcome.planId)]"
    }

    // MARK: - delete_workout

    private func delete(_ arguments: [String: Any]) async -> String {
        guard let workoutId = Coerce.string(arguments["workout_id"]), !workoutId.isEmpty else {
            return "✗ Error: workout_id is required."
        }
        // Snapshot first — after the delete there is nothing left to describe.
        // It doubles as the existence check: never confirm a delete that found
        // nothing (a typo'd id, or a completed activity's id).
        guard let before = DataSyncCoordinator.shared.plannedSnapshot(id: workoutId) else {
            return readOnlyRefusal(workoutId) ?? "✗ No planned workout found for id \(workoutId). List planned workouts with get_workouts first — completed activities cannot be deleted."
        }
        // Delete from every provider the plan reached (not just the active write
        // target), then drop it locally.
        await DataSyncCoordinator.shared.deletePlan(id: workoutId)
        onCard(.workoutDeleted(name: before.name, sport: before.sport, date: before.date,
                               undo: .recreatePlan(workoutDataJSON: WorkoutPayloadBuilder.workoutDataJSON(before.workoutData),
                                                   date: before.date, deload: before.deload)))
        return "✓ Deleted workout \(workoutId)."
    }

    private func cardDate(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}
