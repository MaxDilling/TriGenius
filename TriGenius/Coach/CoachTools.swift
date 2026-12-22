import Foundation

// MARK: - Tool Execution Protocol
// All tool handlers run on the MainActor to allow safe access to CoachMemory.

@MainActor
protocol CoachToolHandler {
    var definitions: [ToolDefinition] { get }
    func execute(name: String, arguments: [String: Any]) async throws -> String
}

// MARK: - Tool Registry

@MainActor
final class CoachToolRegistry {
    private var handlers: [String: any CoachToolHandler] = [:]
    private(set) var allDefinitions: [ToolDefinition] = []

    func register(_ handler: some CoachToolHandler) {
        for def in handler.definitions {
            handlers[def.name] = handler
        }
        allDefinitions.append(contentsOf: handler.definitions)
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard let handler = handlers[name] else {
            return "Error: Unknown tool '\(name)'"
        }
        return try await handler.execute(name: name, arguments: arguments)
    }
}

// MARK: - Activity / health read handler (source-agnostic)
//
// Always registered. Serves `get_power_curve` and `get_metric_history` from the
// local store, which merges every enabled read source (Apple Health + Garmin),
// so the coach sees one unified history regardless of where it came from — plus
// `set_performance_metric`, the coach's write onto the same manual-entry path
// the Statistics screen uses (the `PerformanceMetric` catalog supplies keys,
// units and pace↔speed parsing for both). (Completed/planned workouts are
// served by the unified `get_workouts` in `WorkoutSchedulingToolHandler`.)

@MainActor
final class ActivityReadToolHandler: CoachToolHandler {
    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "get_power_curve",
                description: "Best cycling power (max mean average, watts) at the coaching-relevant durations (5s sprint to 60min threshold, plus the longest effort on record) over a date range, from the stored per-ride power streams — all sources merged. Each point names the ride that set it. Cycling only.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "start_date": ["type": "string", "description": "Start date in YYYY-MM-DD format."],
                        "end_date": ["type": "string", "description": "End date in YYYY-MM-DD format. Defaults to today."]
                    ],
                    "required": ["start_date"]
                ]
            ),
            ToolDefinition(
                name: "get_metric_history",
                description: "Progression of physiological / wellness markers (FTP, critical power, W′, LT pace/HR, CSS, VO2max, max HR, weight, resting HR, HRV, sleep) over time, merged across the athlete's sources. Per metric: `current` (latest value and since when it holds), `summary` (trend and range), and `history` — comma-separated \"YYYY-MM-DD value\" pairs, oldest first, consecutive repeats omitted. Recovery markers (resting HR, HRV, sleep) come daily for ranges up to 14 days and as weekly means beyond. Defaults to the last 6 months; the last 14 days when only recovery markers are requested.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "metrics": ["type": "array", "items": ["type": "string", "enum": PerformanceMetric.all.map(\.key)], "description": "Metrics to read, one or more."],
                        "start_date": ["type": "string", "description": "Start date in YYYY-MM-DD format."],
                        "end_date": ["type": "string", "description": "End date in YYYY-MM-DD format. Defaults to today."]
                    ],
                    "required": ["metrics"]
                ]
            ),
            ToolDefinition(
                name: "set_performance_metric",
                description: "Record a MEASURED physiological marker the athlete reported (a tested FTP, a measured LTHR, a weigh-in, a tested CSS). Stored as an athlete-confirmed manual value that outranks synced readings on its day; workouts scored from that date on use it. Never write estimates or guesses — only real test results and measurements.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "metric": ["type": "string", "enum": PerformanceMetric.editable.map(\.key), "description": "Metric to set."],
                        "value": ["type": "string", "description": "The measured value. A plain number for watts / bpm / kg / ml/kg/min / kJ (w_prime); an m:ss pace for lactate_threshold_speed (per km) and swim_css_speed (per 100 m), e.g. \"4:35\"."],
                        "date": ["type": "string", "description": "Measurement date in YYYY-MM-DD format. Defaults to today."]
                    ],
                    "required": ["metric", "value"]
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        switch name {
        case "get_power_curve":
            return powerCurve(arguments: arguments)
        case "get_metric_history":
            return metricHistory(arguments: arguments)
        case "set_performance_metric":
            return setPerformanceMetric(arguments: arguments)
        default:
            return "Unknown read tool: \(name)"
        }
    }

    private func powerCurve(arguments: [String: Any]) -> String {
        guard let startStr = arguments["start_date"] as? String,
              let start = DateFormatter.ymd.date(from: startStr) else {
            return "✗ Error: start_date must be a YYYY-MM-DD date."
        }
        let end: Date
        if let endStr = arguments["end_date"] as? String {
            guard let parsed = DateFormatter.ymd.date(from: endStr) else {
                return "✗ Error: end_date must be a YYYY-MM-DD date."
            }
            end = parsed
        } else {
            end = Date()
        }
        guard start <= end else { return "✗ Error: start_date must be on or before end_date." }
        let period = ["start": DateFormatter.ymd.string(from: start), "end": DateFormatter.ymd.string(from: end)]
        let records = TrainingDataStore.shared.activities(from: start, to: end)
        let points = PowerCurve.aggregate(records: records)
        guard !points.isEmpty else {
            return "No cycling power data between \(period["start"]!) and \(period["end"]!). Rides store their power curve at ingest; a per-source re-sync in Settings backfills older history."
        }
        // The full 30-point chart grid is chart resolution, not coaching signal:
        // serve only the durations a coach reasons about, plus the longest
        // effort on record (which anchors endurance judgement).
        let coachDurations: Set<Int> = [5, 15, 60, 180, 300, 420, 1200, 3600]
        let longest = points.map(\.durationSeconds).max()
        let curve: [[String: Any]] = points
            .filter { coachDurations.contains($0.durationSeconds) || $0.durationSeconds == longest }
            .map { p in
                ["duration": PowerCurve.durationLabel(p.durationSeconds),
                 "watts": Int(p.watts.rounded()),
                 "ride": p.activityName,
                 "date": DateFormatter.ymd.string(from: p.date)]
            }
        return String(compactJSON: ["period": period, "curve": curve])
    }

    private func metricHistory(arguments: [String: Any]) -> String {
        let requested = (arguments["metrics"] as? [Any])?.compactMap(Coerce.string) ?? []
        guard !requested.isEmpty else {
            return "✗ Error: metrics must be a non-empty array of metric keys."
        }
        var metrics: [PerformanceMetric] = []
        for key in requested {
            guard let m = PerformanceMetric.metric(for: key) else {
                return "✗ Error: unknown metric '\(key)' — must be one of: \(PerformanceMetric.all.map(\.key).joined(separator: ", "))."
            }
            metrics.append(m)
        }
        let end: Date
        if let endStr = arguments["end_date"] as? String {
            guard let parsed = DateFormatter.ymd.date(from: endStr) else {
                return "✗ Error: end_date must be a YYYY-MM-DD date."
            }
            end = parsed
        } else {
            end = Date()
        }
        let start: Date
        if let startStr = arguments["start_date"] as? String {
            guard let parsed = DateFormatter.ymd.date(from: startStr) else {
                return "✗ Error: start_date must be a YYYY-MM-DD date."
            }
            start = parsed
        } else if metrics.allSatisfy({ $0.group == .recovery }) {
            start = Calendar.current.date(byAdding: .day, value: -14, to: end)!
        } else {
            start = Calendar.current.date(byAdding: .month, value: -6, to: end)!
        }
        guard start <= end else { return "✗ Error: start_date must be on or before end_date." }
        return String(compactJSON: [
            "period": ["start": DateFormatter.ymd.string(from: start), "end": DateFormatter.ymd.string(from: end)],
            "metrics": metrics.map { metricEntry($0, start: start, end: end) }
        ])
    }

    /// One metric's response entry. `current` comes from the full series so a
    /// marker that last changed before the window still reports its live value;
    /// summary + history come from the window.
    private func metricEntry(_ metric: PerformanceMetric, start: Date, end: Date) -> [String: Any] {
        var entry: [String: Any] = ["metric": metric.key]
        if !metric.unit.isEmpty { entry["unit"] = metric.unit }
        let all = TrainingDataStore.shared.metricHistory(metric.key)
        guard !all.isEmpty else {
            entry["history"] = "no stored values — the athlete's sources have never reported this marker"
            return entry
        }
        entry["current"] = currentLine(metric, series: all)
        // A derived threshold must never read back as a measurement.
        if all.last?.isEstimated == true, let note = metric.estimateNote { entry["basis"] = note }
        let window = all.filter { $0.date >= start && $0.date <= end }
        guard let first = window.first else {
            entry["history"] = "no readings in this period"
            return entry
        }
        // A flat window carries no trend — say so instead of listing repeats.
        if window.count > 1, window.allSatisfy({ metric.format($0.value) == metric.format(first.value) }) {
            entry["history"] = "unchanged in this period (\(window.count) readings)"
            return entry
        }
        let weekly = metric.group == .recovery && end.timeIntervalSince(start) > 14.5 * 86_400
        if weekly { entry["resolution"] = "weekly_mean" }
        if window.count > 1 { entry["summary"] = summaryLine(metric, window: window) }
        entry["history"] = dropRepeats(weekly ? MetricPoint.weeklyMeans(window) : window, format: metric.format)
            .map { "\(DateFormatter.ymd.string(from: $0.date)) \(metric.format($0.value))" }
            .joined(separator: ", ")
        return entry
    }

    /// "56 since 2026-05-31 (last reading 2026-07-13)" — since = start of the
    /// value's current run, so a stable-and-confirmed marker reads differently
    /// from a stale one.
    private func currentLine(_ metric: PerformanceMetric, series: [MetricPoint]) -> String {
        let last = series.last!
        let display = metric.format(last.value)
        var since = last.date
        for p in series.reversed().dropFirst() {
            guard metric.format(p.value) == display else { break }
            since = p.date
        }
        var line = "\(display) since \(DateFormatter.ymd.string(from: since))"
        if since != last.date { line += " (last reading \(DateFormatter.ymd.string(from: last.date)))" }
        return line
    }

    /// Recovery markers: level + band. Capacity markers: first → last with the
    /// delta and (past ~6 weeks) a per-month rate, plus the window's extremes.
    private func summaryLine(_ metric: PerformanceMetric, window: [MetricPoint]) -> String {
        let values = window.map(\.value)
        let lo = values.min()!, hi = values.max()!
        if metric.group == .recovery {
            let mean = values.reduce(0, +) / Double(values.count)
            return "mean \(metric.format(mean)), low \(metric.format(lo)), high \(metric.format(hi))"
        }
        let first = window.first!, last = window.last!
        var s = "\(metric.format(first.value)) → \(metric.format(last.value))"
        if let delta = deltaText(metric, from: first, to: last) { s += " (\(delta))" }
        // Speed-stored markers display as pace, where the *smaller* speed is the
        // slower pace — "low/high" would read backwards.
        s += metric.paceDistanceM == nil
            ? ", low \(metric.format(lo)), high \(metric.format(hi))"
            : ", slowest \(metric.format(lo)), fastest \(metric.format(hi))"
        s += ", \(window.count) readings"
        return s
    }

    /// Signed first→last change, with a per-month rate once the readings span
    /// ~6 weeks (a rate over less is extrapolation). Pace-displayed markers
    /// delta in pace seconds; nil when the change rounds away.
    private func deltaText(_ metric: PerformanceMetric, from first: MetricPoint, to last: MetricPoint) -> String? {
        let months = last.date.timeIntervalSince(first.date) / (30.44 * 86_400)
        if let dist = metric.paceDistanceM {
            guard first.value > 0, last.value > 0 else { return nil }
            let deltaSec = dist / last.value - dist / first.value
            guard abs(deltaSec) >= 1 else { return nil }
            var s = String(format: "%+.0fs", deltaSec)
            if months >= 1.4 { s += String(format: ", %+.1fs/mo", deltaSec / months) }
            return s
        }
        let delta = last.value - first.value
        let formatted = metric.format(abs(delta))
        guard delta != 0, Double(formatted) ?? 0 != 0 else { return nil }
        var s = "\(delta < 0 ? "-" : "+")\(formatted)"
        if months >= 1.4 { s += String(format: ", %+.1f/mo", delta / months) }
        return s
    }

    /// Omit points repeating the previous displayed value, always keeping the
    /// first and last so the window's endpoints stay visible.
    private func dropRepeats(_ points: [MetricPoint], format: (Double) -> String) -> [MetricPoint] {
        guard points.count > 2 else { return points }
        var kept: [MetricPoint] = [points[0]]
        for p in points.dropFirst().dropLast() where format(p.value) != format(kept.last!.value) {
            kept.append(p)
        }
        kept.append(points.last!)
        return kept
    }

    private func setPerformanceMetric(arguments: [String: Any]) -> String {
        guard let key = arguments["metric"] as? String,
              let metric = PerformanceMetric.editable.first(where: { $0.key == key }) else {
            return "✗ Error: metric must be one of: \(PerformanceMetric.editable.map(\.key).joined(separator: ", "))."
        }
        guard let raw = Coerce.string(arguments["value"]), let value = metric.parse(raw), value > 0 else {
            let hint = metric.storageUnit == "m_per_s" ? "an m:ss pace, e.g. \"4:35\"" : "a positive number"
            return "✗ Error: value for \(key) must be \(hint)."
        }
        let date: Date
        if let dateStr = arguments["date"] as? String {
            guard let parsed = DateFormatter.ymd.date(from: dateStr) else {
                return "✗ Error: date must be a YYYY-MM-DD date."
            }
            date = parsed
        } else {
            date = Date()
        }
        guard date <= Date() else { return "✗ Error: date must not be in the future — only record measurements that already happened." }
        TrainingDataStore.shared.setManualMetric(key: key, value: value, unit: metric.storageUnit, date: date)
        let display = "\(metric.format(value))\(metric.unit.isEmpty ? "" : " \(metric.unit)")"
        return String(compactJSON: [
            "message": "Recorded \(metric.title) \(display). Workouts scored from this date on use it; already-scored past workouts keep their TSS (a re-sync in Settings rescores them).",
            "metric": key,
            "value": metric.format(value),
            "date": DateFormatter.ymd.string(from: date)
        ])
    }
}

// MARK: - Profile Tool Handler

@MainActor
final class ProfileToolHandler: CoachToolHandler {
    private let memory: CoachMemory

    init(memory: CoachMemory) {
        self.memory = memory
    }

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "update_athlete_profile",
                description: "Persist general athlete facts in long-term memory: identity, goals, weekly structure, training preferences and feedback. Sport-specific facts (abilities, limitations, injuries, equipment) go through update_sport_profile instead. remove_* fields take the [xxxx] id shown next to the entry in your athlete context.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string", "description": "Athlete name."],
                        "add_goal": ["type": "string", "description": "Goal to add."],
                        "remove_goal": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the goal to remove."],
                        "motivation": ["type": "string", "description": "The why behind the goals (e.g. \"first triathlon, racing with friends\"). Replaces the stored motivation."],
                        "max_weekly_hours": ["type": "integer", "description": "Maximum training hours per week."],
                        "preferred_rest_day": ["type": "string", "description": "Preferred rest day."],
                        "add_preference": ["type": "string", "description": "Training like/dislike or arrangement to honor by default, prefixed with the sport where relevant (e.g. \"Run: likes strides on easy runs\", \"prefers not to train in the morning\")."],
                        "remove_preference": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the preference to remove."],
                        "feedback": ["type": "string", "description": "Athlete feedback to record."],
                        "feedback_category": ["type": "string", "description": "Feedback category: schedule, intensity, recovery, injury, or progress."]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "update_sport_profile",
                description: "Persist sport-specific athlete facts: level, focus, abilities, equipment, limitations and injuries. A limitation or injury is a HARD LIMIT (binding); a like/dislike belongs in update_athlete_profile's add_preference instead. To update an existing limitation/injury, remove it by id and add the new wording in the same call. remove_* fields take the [xxxx] id shown next to the entry in your athlete context.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "sport": [
                            "type": "string",
                            "enum": ["swimming", "cycling", "running", "strength"],
                            "description": "The sport to update."
                        ],
                        "level": ["type": "string", "description": "Sport level: beginner, intermediate, or advanced."],
                        "focus": ["type": "string", "description": "Current training focus for the sport."],
                        "add_ability": ["type": "string", "description": "Ability the athlete has (e.g. \"freestyle (25m)\")."],
                        "add_equipment": ["type": "string", "description": "Equipment available for the sport."],
                        "add_limitation": ["type": "string", "description": "Binding limitation to persist (a can't-do or must-not)."],
                        "limitation_reason": ["type": "string", "description": "Optional reason for the limitation."],
                        "remove_limitation": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the limitation to remove."],
                        "add_injury": ["type": "string", "description": "Injury affecting the sport. Requires injury_impact."],
                        "injury_impact": ["type": "string", "description": "How the injury constrains training right now."],
                        "remove_injury": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the injury entry to remove (resolved, or replaced by an updated entry)."],
                        "training_place": ["type": "string", "enum": StrengthProfile.Place.allCases.map(\.rawValue), "description": "Strength only: where the athlete trains — fixes the equipment get_exercises offers."],
                        "excluded_areas": ["type": "array", "items": ["type": "string", "enum": StrengthProfile.Area.allCases.map(\.rawValue)], "description": "Strength only: every area to work around, replacing the stored list ([] clears it). Removes the exercises loading it — exclusion only, never a diagnosis."]
                    ],
                    "required": ["sport"]
                ]
            ),
            ToolDefinition(
                name: "read_knowledge",
                description: "Read coaching knowledge files on specific topics: cycling, running, swimming, injuries, workouts, strength, or trainingplan. Always call this FIRST when answering sport-specific training questions, read the 'workouts' topic before building structured workouts with add_workouts, 'strength' before planning a gym session, and the 'trainingplan' topic before building or adjusting the season plan with set_atp/set_atp_event.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "topic": [
                            "type": "string",
                            "enum": ["cycling", "running", "swimming", "injuries", "workouts", "strength", "trainingplan"],
                            "description": "The topic to read."
                        ]
                    ],
                    "required": ["topic"]
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        switch name {
        case "update_athlete_profile":
            return updateProfile(arguments: arguments)
        case "update_sport_profile":
            return updateSportProfile(arguments: arguments)
        case "read_knowledge":
            let topic = arguments["topic"] as? String ?? ""
            return knowledgeSummary(for: topic)
        default:
            return "Unknown profile tool: \(name)"
        }
    }

    private func updateProfile(arguments: [String: Any]) -> String {
        var updates: [String] = []
        var errors: [String] = []

        if let name = arguments["name"] as? String {
            memory.updateProfile { $0.name = name }
            updates.append("name → \(name)")
        }
        if let goal = arguments["add_goal"] as? String {
            memory.updateProfile { p in
                if !p.goals.contains(goal) { p.goals.append(goal) }
            }
            updates.append("added goal: \(goal)")
        }
        if let ref = arguments["remove_goal"] as? String {
            if let goal = memory.userProfile.goals.first(where: { MemoryRef.id($0) == ref }) {
                memory.updateProfile { p in p.goals.removeAll { $0 == goal } }
                updates.append("removed goal: \(goal)")
            } else {
                errors.append("remove_goal: no goal with id [\(ref)]")
            }
        }
        if let motivation = arguments["motivation"] as? String {
            memory.updateProfile { $0.motivation = motivation }
            updates.append("motivation → \(motivation)")
        }
        if let hours = arguments["max_weekly_hours"] as? Int {
            memory.updateWeeklyStructure { $0.maxHours = hours }
            updates.append("max weekly hours → \(hours)")
        }
        if let day = arguments["preferred_rest_day"] as? String {
            memory.updateWeeklyStructure { $0.preferredRestDay = day }
            updates.append("rest day → \(day)")
        }
        if let pref = arguments["add_preference"] as? String {
            memory.updatePreferences { p in
                if !p.trainingPreferences.contains(pref) { p.trainingPreferences.append(pref) }
            }
            updates.append("preference added: \(pref)")
        }
        if let ref = arguments["remove_preference"] as? String {
            if let pref = memory.preferences.trainingPreferences.first(where: { MemoryRef.id($0) == ref }) {
                memory.updatePreferences { p in p.trainingPreferences.removeAll { $0 == pref } }
                updates.append("preference removed: \(pref)")
            } else {
                errors.append("remove_preference: no preference with id [\(ref)]")
            }
        }
        if let fb = arguments["feedback"] as? String {
            let cat = arguments["feedback_category"] as? String ?? "general"
            memory.addFeedback(fb, category: cat)
            updates.append("feedback recorded")
        }
        return Self.report(updates: updates, errors: errors)
    }

    private func updateSportProfile(arguments: [String: Any]) -> String {
        guard let sport = arguments["sport"] as? String,
              ["swimming", "cycling", "running", "strength"].contains(sport) else {
            return "✗ Error: sport must be one of swimming, cycling, running, strength."
        }
        var updates: [String] = []
        var errors: [String] = []

        if let lvl = arguments["level"] as? String {
            memory.updateSportProgress(sport: sport) { $0.currentLevel = lvl }
            updates.append("level: \(lvl)")
        }
        if let focus = arguments["focus"] as? String {
            memory.updateSportProgress(sport: sport) { $0.currentFocus = focus }
            updates.append("focus: \(focus)")
        }
        if let ability = arguments["add_ability"] as? String {
            memory.updateSportProgress(sport: sport) { sp in
                if !sp.abilities.contains(ability) { sp.abilities.append(ability) }
            }
            updates.append("ability: \(ability)")
        }
        if let eq = arguments["add_equipment"] as? String {
            memory.updateSportProgress(sport: sport) { sp in
                if !sp.equipment.contains(eq) { sp.equipment.append(eq) }
            }
            updates.append("equipment: \(eq)")
        }
        if let lim = arguments["add_limitation"] as? String {
            let reason = arguments["limitation_reason"] as? String
            memory.updateSportProgress(sport: sport) { sp in
                var d: [String: Any] = ["item": lim]
                if let r = reason { d["reason"] = r }
                if let limitation = Limitation(from: d) { sp.limitations.append(limitation) }
            }
            updates.append("limitation: \(lim)")
        }
        if let ref = arguments["remove_limitation"] as? String {
            if let hit = memory.sportProgress.progress(for: sport).limitations.first(where: { $0.refId == ref }) {
                memory.updateSportProgress(sport: sport) { sp in sp.limitations.removeAll { $0.refId == ref } }
                updates.append("removed limitation: \(hit.item)")
            } else {
                errors.append("remove_limitation: no \(sport) limitation with id [\(ref)]")
            }
        }
        if let injury = arguments["add_injury"] as? String {
            if let impact = arguments["injury_impact"] as? String,
               let entry = InjuryImpact(from: ["injury": injury, "impact": impact]) {
                memory.updateSportProgress(sport: sport) { $0.injuriesAffecting.append(entry) }
                updates.append("injury: \(injury)")
            } else {
                errors.append("add_injury needs injury_impact — not saved")
            }
        }
        if let ref = arguments["remove_injury"] as? String {
            if let hit = memory.sportProgress.progress(for: sport).injuriesAffecting.first(where: { $0.refId == ref }) {
                memory.updateSportProgress(sport: sport) { sp in sp.injuriesAffecting.removeAll { $0.refId == ref } }
                updates.append("removed injury: \(hit.injury)")
            } else {
                errors.append("remove_injury: no \(sport) injury with id [\(ref)]")
            }
        }
        if let raw = arguments["training_place"] as? String {
            if sport == "strength", let place = StrengthProfile.Place(rawValue: raw) {
                memory.updateSportProgress(sport: sport) { $0.trainingPlace = place.rawValue }
                updates.append("trains at: \(place.label.lowercased())")
            } else {
                errors.append("training_place: strength only, one of \(StrengthProfile.Place.allCases.map(\.rawValue).joined(separator: ", "))")
            }
        }
        if let raw = arguments["excluded_areas"] as? [String] {
            let areas = raw.compactMap(StrengthProfile.Area.init(rawValue:))
            if sport == "strength", areas.count == raw.count {
                memory.updateSportProgress(sport: sport) { $0.excludedAreas = areas.map(\.rawValue) }
                updates.append("works around: \(areas.isEmpty ? "nothing" : areas.map(\.label).joined(separator: ", "))")
            } else {
                errors.append("excluded_areas: strength only, each one of \(StrengthProfile.Area.allCases.map(\.rawValue).joined(separator: ", "))")
            }
        }
        return Self.report(updates: updates.map { "[\(sport)] \($0)" }, errors: errors)
    }

    /// One result line per outcome: what saved, and — explicitly — what didn't.
    /// A silently dropped field is unrecoverable for the model, so every ignored
    /// or failed field is named.
    private static func report(updates: [String], errors: [String]) -> String {
        var lines: [String] = []
        if !updates.isEmpty { lines.append("✓ Saved: " + updates.joined(separator: ", ")) }
        if !errors.isEmpty { lines.append("✗ " + errors.joined(separator: "; ")) }
        return lines.isEmpty ? "No recognized fields provided — nothing saved." : lines.joined(separator: "\n")
    }

    /// Maps a topic to its knowledge file (in `Assets/Knowledge/`).
    private static let knowledgeFiles: [String: (resource: String, ext: String)] = [
        "cycling":  ("CYCLING",  "md"),
        "running":  ("RUNNING",  "md"),
        "swimming": ("SWIMMING", "md"),
        "injuries": ("INJURIES", "MD"),
        "workouts": ("WORKOUTS", "md"),
        "strength": ("STRENGTH", "md"),
        "trainingplan": ("TRAININGSPLAN", "md")
    ]

    private func knowledgeSummary(for topic: String) -> String {
        guard let entry = Self.knowledgeFiles[topic] else {
            let available = Self.knowledgeFiles.keys.sorted().joined(separator: ", ")
            return "Unknown topic: \(topic). Available: \(available)."
        }

        // Synchronized groups copy the .md files into the bundle's resource
        // root (flattened), so look them up by name without a subdirectory.
        guard let url = Bundle.main.url(forResource: entry.resource, withExtension: entry.ext),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return "Knowledge file \(entry.resource).\(entry.ext) is not bundled."
        }
        return contents
    }
}

// MARK: - Calendar Tool Handler
//
// Always registered (like ProfileToolHandler), independent of the active data
// source. Exposes the athlete's real-world schedule so the coach can plan
// workouts around busy days. As a JSON-Schema tool it works for both backends
// automatically — no backend-specific code.

@MainActor
final class CalendarToolHandler: CoachToolHandler {
    private let calendar = CalendarService.shared

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "read_calendar_availability",
                description: "Read the athlete's real-world schedule (busy/free windows) from their device calendar for a date range. Returns per-day busy minutes and the events on each day. Use ONLY when the athlete has NOT named a day/time, or when planning several days ahead. When the athlete states a time (\"tomorrow 08:00\"), schedule it directly — and treat their own calendar entries about training as plans, never as conflicts.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "start_date": ["type": "string", "description": "Start date in YYYY-MM-DD format. Defaults to today."],
                        "end_date": ["type": "string", "description": "End date in YYYY-MM-DD format. Defaults to 7 days after the start."]
                    ],
                    "required": []
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard name == "read_calendar_availability" else {
            return "Unknown calendar tool: \(name)"
        }

        let granted = await calendar.requestAccess()
        guard granted else {
            return "Calendar access is not granted. Ask the athlete to enable 'Calendar' for TriGenius in Settings to plan around their schedule."
        }

        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = (arguments["start_date"] as? String).flatMap(DateFormatter.ymd.date(from:)) ?? today
        let defaultEnd = cal.date(byAdding: .day, value: 7, to: start) ?? start
        let end = (arguments["end_date"] as? String).flatMap(DateFormatter.ymd.date(from:)) ?? defaultEnd

        let days = calendar.availability(from: start, to: max(start, end))
        let payload: [[String: Any]] = days.map { day in
            [
                "date": DateFormatter.ymd.string(from: day.date),
                "busy_minutes": day.busyMinutes,
                "all_day_event": day.allDay,
                "events": day.windows.map { w -> [String: Any] in
                    [
                        "title": w.title,
                        "all_day": w.isAllDay,
                        "start": Self.timeFormatter.string(from: w.start),
                        "end": Self.timeFormatter.string(from: w.end),
                        "duration_minutes": w.durationMinutes
                    ]
                }
            ]
        }
        let data: [String: Any] = [
            "days": payload,
            "count": payload.count,
            "range": ["start": DateFormatter.ymd.string(from: start), "end": DateFormatter.ymd.string(from: max(start, end))]
        ]
        let json = String(compactJSON: data)
        return "✓ Calendar availability for \(payload.count) day(s)\n\(json)"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}

// MARK: - Training Load Tool Handler
//
// Always-on and source-agnostic: the injury-relevant *derived* layer on top of
// the local store, computed by `TrainingLoadAnalytics` so it reads the same
// whether activities came from Garmin or Apple Health. Replaces Garmin's
// `get_training_status` (which returned a single, Garmin-only ACWR number — the
// framing INJURIES.MD / CYCLING.md §5 explicitly advise against).

@MainActor
final class TrainingLoadToolHandler: CoachToolHandler {

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "get_training_load",
                description: "Source-agnostic training-load & injury-risk summary derived from stored activities (works for both Garmin and Apple Health). Per sport: weekly volume and week-over-week ramp rate, longest session in the last 7 days vs the prior 30-day longest (the long-session progression check), long-session share of weekly volume, and average sessions/week. Plus acute (ATL, 7d) and chronic (CTL, 42d) load reported SEPARATELY with a week-over-week TSS step change — deliberately not a single ACWR ratio. Use it to judge ramp/overload and long-session spikes before adjusting the plan.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "weeks": ["type": "integer", "description": "How many recent weeks to analyse (3–12). Default 6."]
                    ],
                    "required": []
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard name == "get_training_load" else { return "Unknown training-load tool: \(name)" }
        let weeks = min(max((arguments["weeks"] as? Int) ?? 6, 3), 12)
        let summary = TrainingLoadAnalytics.summary(weeks: weeks)
        guard summary.hasData else {
            return "No training-load data yet — the local activity history is empty. Sync activities first."
        }
        return String(compactJSON: Self.dict(from: summary))
    }

    private static func dict(from s: TrainingLoadSummary) -> [String: Any] {
        var sports: [[String: Any]] = []
        for m in s.perSport {
            var d: [String: Any] = [
                "sport": m.family.displayName.lowercased(),
                "current_week": [
                    "distance_km": round1(m.currentWeekDistanceKm),
                    "duration_minutes": round1(m.currentWeekDurationMinutes),
                    "sessions": m.currentWeekSessions
                ],
                "baseline_weekly_avg": [
                    "distance_km": round1(m.baselineWeeklyDistanceKm),
                    "duration_minutes": round1(m.baselineWeeklyDurationMinutes)
                ],
                "avg_sessions_per_week": round1(m.avgSessionsPerWeek)
            ]
            if let r = m.rampRate { d["ramp_rate_pct"] = round1(r * 100) }
            if let r = m.recentLongest { d["longest_last_7d"] = longestDict(r) }
            if let b = m.baselineLongest { d["longest_prior_30d"] = longestDict(b) }
            if let p = m.longestProgressionRatio { d["longest_progression_pct"] = round1((p - 1) * 100) }
            if let share = m.longSessionShare { d["long_session_share_pct"] = round1(share * 100) }
            sports.append(d)
        }
        var out: [String: Any] = ["weeks": s.weeks, "per_sport": sports]
        if let l = s.load {
            out["load"] = [
                "fatigue_atl_7d": round1(l.atl),
                "fitness_ctl_42d": round1(l.ctl),
                "form_tsb": round1(l.tsb),
                "current_week_tss": round1(l.currentWeekTSS),
                "prior_week_tss": round1(l.priorWeekTSS),
                "week_over_week_tss_delta": round1(l.weekOverWeekTSSDelta),
                "note": "Acute (ATL) and chronic (CTL) are reported separately on purpose — do not collapse into an ACWR gate (Impellizzeri 2020/21). Watch for step changes."
            ]
        }
        return out
    }

    private static func longestDict(_ s: LongestSession) -> [String: Any] {
        [
            "distance_km": round1(s.distanceKm),
            "duration_minutes": round1(s.durationMinutes),
            "date": DateFormatter.ymd.string(from: s.date),
            "name": s.name
        ]
    }

    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
}

// MARK: - Workout Feedback Tool Handler
//
// Always-on and source-agnostic. Lets the coach record the athlete's subjective
// post-session feedback (Garmin's "How did you feel?" + perceived-effort prompt)
// against a completed activity, stored as a local override on the activity record
// so get_workouts surfaces it — independent of whether the activity came from
// Garmin or Apple Health. The matching read-side fields (feel / rpe / notes) are
// populated from Garmin directly in GarminService.formatActivityRecord.

@MainActor
final class WorkoutFeedbackToolHandler: CoachToolHandler {

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "log_workout_feedback",
                description: "Record the athlete's subjective feedback on a completed activity, mirroring Garmin's post-workout prompt. Pass the activity's `workout_id` from get_workouts (status `completed`). `feel` is a 1–5 scale (1 = very weak, 3 = normal, 5 = very strong), `rpe` is the session perceived effort on a 1–10 scale (Borg CR10), and `note` is an optional free-text comment. Stored locally on the activity and surfaced by get_workouts. Provide at least one of feel / rpe / note.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "workout_id": ["type": "string", "description": "Workout id from get_workouts (status completed)."],
                        "feel": ["type": "integer", "description": "How the session felt, 1–5 (1 very weak … 5 very strong)."],
                        "rpe": ["type": "integer", "description": "Session perceived effort, 1–10 (Borg CR10)."],
                        "note": ["type": "string", "description": "Optional free-text comment on the session."]
                    ],
                    "required": ["workout_id"]
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard name == "log_workout_feedback" else { return "Unknown feedback tool: \(name)" }
        guard let id = Coerce.string(arguments["workout_id"]), !id.isEmpty else {
            return "✗ Error: workout_id is required."
        }
        let feel = Coerce.int(arguments["feel"])
        let rpe = Coerce.int(arguments["rpe"])
        let note = (Coerce.string(arguments["note"])?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        guard feel != nil || rpe != nil || note != nil else {
            return "✗ Error: provide at least one of feel (1–5), rpe (1–10), or note."
        }
        if let feel, !(1...5).contains(feel) { return "✗ Error: feel must be between 1 and 5." }
        if let rpe, !(1...10).contains(rpe) { return "✗ Error: rpe must be between 1 and 10." }

        let ok = TrainingDataStore.shared.setWorkoutFeedback(activityId: id, feel: feel, rpe: rpe, note: note)
        guard ok else {
            return "✗ No completed activity found for id \(id). List it with get_workouts (status completed) first."
        }
        var saved: [String] = []
        if let feel { saved.append("feel \(feel)/5") }
        if let rpe { saved.append("RPE \(rpe)/10") }
        if note != nil { saved.append("note") }
        return "✓ Saved feedback for \(id): \(saved.joined(separator: ", "))."
    }
}

// MARK: - Garmin Tool Handler (Garmin-only read extras)
//
// Registered only when Garmin is an active READ source. The source-agnostic reads
// (`get_metric_history`/`get_power_curve` in `ActivityReadToolHandler`,
// `get_workouts` in `WorkoutSchedulingToolHandler`) and planned-workout writes are
// brand-neutral. What's left here is what is genuinely Garmin-specific: the
// settings resync.

@MainActor
final class GarminToolHandler: CoachToolHandler {
    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "sync_user_settings",
                description: "Refresh the athlete's Garmin-derived settings & metrics: wellness (sleep/HRV/resting HR), historical performance (FTP, VO2max, thresholds, CSS, weight) and training zones. Use when the athlete says they updated values in Garmin.",
                parameters: ["type": "object", "properties": [:], "required": []]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard await GarminAuth.shared.isAuthenticated else {
            return "Garmin is not connected. Please sign in under 'Read From → Garmin' in Settings."
        }
        guard name == "sync_user_settings" else { return "Unknown Garmin tool: \(name)" }
        return await DataSyncCoordinator.shared.refreshGarminMetrics()
    }
}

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
                description: "List the athlete's workouts, lean and TSS-focused. `status` selects what comes back: \"completed\" (finished activities, each with its `tss` and how it was derived `tss_basis`), \"planned\" (open, editable sessions — each carries a ready-to-reuse `workout_data`), or \"all\" (both). Every row has a `workout_id` — the id modify_workout / move_workout / delete_workout / log_workout_feedback need. A planned row with a `race_event_id` is a race from the season plan, with its `expected_tss` and `expected_minutes`: it cannot be modified, moved or deleted here — change it with set_atp_event. A planned row with `adaptive_suggestion: true` is a Garmin Coach suggestion: Garmin re-plans it daily around the athlete's own workouts, so it is never a conflict — schedule what the athlete needs on any day; it cannot be modified, moved or deleted. Optional `sport` filter and `start_date`/`end_date` range (defaults: completed → last 14 days, planned → next 28). `detailed: true` adds the per-lap/interval breakdown for completed workouts (capped to 5 rows). (For the athlete's real-world busy/free time, use read_calendar_availability instead.)",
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
                description: "The athlete's workout library: sessions saved as templates. One line per template, `template_id — name · sport · exercise_ids (strength; * = auto weight) or duration`. Call it before writing a session: when a template fits, schedule it with schedule_template instead of writing a new workout or copying an old one.",
                parameters: ["type": "object", "properties": [:], "required": []]
            ),
            ToolDefinition(
                name: "schedule_template",
                description: "Schedule a library template (template_id from get_templates) on one or more dates — a weekly routine is one call with every date. Its automatic values (load auto, target_percent) are set 4 days before each session, and only then is it sent to the watch; later edits of the template reach every session not set yet.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "template_id": ["type": "string", "description": "Template ID from get_templates."],
                        "dates": ["type": "array", "items": ["type": "string"], "description": "Target dates in YYYY-MM-DD format, e.g. the next five Mondays."]
                    ],
                    "required": ["template_id", "dates"]
                ]
            ),
            ToolDefinition(
                name: "save_template",
                description: "Create a library template, or change one (template_id from get_templates). Same workout_data as add_workouts, without a date; for a session that repeats, give strength exercises load auto and endurance targets as target_percent, so each session gets current values. A change merges top-level fields into the template (include `steps` to replace its structure) and reaches every planned session from it not set yet. Save one when the athlete asks, or when a session will repeat (a weekly gym routine), then plan it with schedule_template.",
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
                description: "Delete a PLANNED workout by its workout_id (from get_workouts, status planned) — locally and from every device/service it was pushed to. Completed activities cannot be deleted.",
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
                                    "date": ["type": "string", "description": "Target date in YYYY-MM-DD format."]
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
    private static func exerciseCatalog(group: String?, equipment: String?, profile: StrengthProfile) -> String {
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
            lines.append("\(template.id) — " + [template.name, template.sport, content].compactMap { $0 }.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }

    /// Where a written plan went: to the target, held until its automatic
    /// values are set, or kept locally after a failed push.
    private static func destination(_ outcome: PlanWriteOutcome) -> String {
        if let held = outcome.heldUntil {
            return "→ \(outcome.targetName) on \(DateFormatter.ymd.string(from: held)), once its automatic values are set"
        }
        return outcome.pushed ? "→ \(outcome.targetName)" : "saved locally, \(outcome.targetName) push failed: \(outcome.pushMessage)"
    }

    private func scheduleTemplate(_ arguments: [String: Any]) async -> String {
        guard let id = Coerce.string(arguments["template_id"]), let template = TrainingDataStore.shared.template(id: id) else {
            return "✗ No template found for that template_id. List them with get_templates first."
        }
        guard let dates = arguments["dates"] as? [String], !dates.isEmpty else { return "✗ Error: dates is missing or empty." }
        var lines: [String] = []
        for dateStr in dates {
            guard let date = DateFormatter.ymd.date(from: dateStr) else {
                lines.append("- \(dateStr) — ✗ invalid date (use YYYY-MM-DD)")
                continue
            }
            switch await DataSyncCoordinator.shared.addPlan(workoutData: template.workoutData, date: date, templateId: template.id) {
            case .rejected(let errors):
                lines.append("- \(dateStr) — ✗ rejected (implausible): \(errors.joined(separator: "; "))")
            case .success(let outcome):
                onCard(.workout(id: outcome.planId, caption: "Scheduled", undo: .deletePlan(id: outcome.planId)))
                lines.append("- \(dateStr) \(outcome.name) \(Self.destination(outcome)) [id: \(outcome.planId)]")
            }
        }
        return (["Scheduled '\(template.name)' on \(dates.count) date(s):"] + lines).joined(separator: "\n")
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
            switch await DataSyncCoordinator.shared.addPlan(workoutData: raw, date: date) {
            case .rejected(let errors):
                lines.append("- \(dateStr) — ✗ rejected (implausible): \(errors.joined(separator: "; "))")
            case .success(let outcome):
                // The plan exists locally even when the target push failed — card either way.
                onCard(.workout(id: outcome.planId, caption: "Scheduled",
                                undo: .deletePlan(id: outcome.planId)))
                if outcome.pushed || outcome.heldUntil != nil { ok += 1 }
                let suffix = outcome.notes.isEmpty ? "" : " (\(outcome.notes.joined(separator: "; ")))"
                lines.append("- \(dateStr) \(outcome.name) \(Self.destination(outcome))\(suffix) [id: \(outcome.planId)]")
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
                                                       workoutDataJSON: WorkoutPayloadBuilder.workoutDataJSON(before.workoutData))))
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
                                                   date: before.date)))
        return "✓ Deleted workout \(workoutId)."
    }

    private func cardDate(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}
