import Foundation

// MARK: - Activity / health read handler (source-agnostic)
//
// Always registered. Serves `get_power_curve`, `get_pace_curve`, `analyze_workout`
// and `get_metric_history` from the local store, which merges every enabled read source (Apple Health + Garmin),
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
                name: "get_pace_curve",
                description: "The athlete's best RUNNING times over a date range: for each distance (400 m, 800 m, 1 km, 1 mile, 2, 3, 5, 10, 15 km, half marathon, 30 km, marathon) the shortest time run, from any part of any run. Use it for personal bests, race predictions and progress in running speed. Every entry has `distance`, `time`, `pace_per_km`, and the run that set it: `run`, `workout_id`, `date`. Times are clock times: pauses count, hills are NOT adjusted for. Most best times come from training runs, so the athlete could be faster in a race. A distance missing from the list was not run in this range: say so, never estimate its time. If `runs_not_loaded` is present, those runs are missing from the result: tell the athlete a best time may still improve. `runs_not_counted` is the number of runs without GPS (such as on a treadmill) or with a faulty recording. Running only; for cycling use get_power_curve.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "start_date": ["type": "string", "description": "Start date in YYYY-MM-DD format. For all-time bests use a date years back, e.g. \"2000-01-01\"."],
                        "end_date": ["type": "string", "description": "End date in YYYY-MM-DD format. Defaults to today."]
                    ],
                    "required": ["start_date"]
                ]
            ),
            ToolDefinition(
                name: "analyze_workout",
                description: "Everything recorded in ONE completed workout, condensed. Call it when the athlete asks how a specific session went, about their pacing, heart rate during it, running form or cadence. It returns what get_workouts lists for the workout, plus: time in every zone in seconds; `first_half` and `second_half` (equal recorded time) with average heart rate, pace or power, cadence and for a run the running form; `splits` for a run (each row ends at `to_km`) or a ride (each row ends at `to_min`); `heart_rate_drift_pct`. A swim has its `intervals`, a strength session its sets, a triathlon or brick one entry per discipline in `legs`. How to read it: `heart_rate_drift_pct` is how much less pace (run) or power (ride) each heartbeat gave in the second half: under 5 is steady, more means fatigue, heat or a start that was too fast. It only means something for an even effort: ignore it for intervals and hilly runs. `net_elevation_m` is how much higher the part ends than it starts: a slow split with a high value is a climb, not a weak split. Pace is not adjusted for hills. `vertical_oscillation_cm` is the bounce per step and `vertical_ratio_pct` that bounce as a share of the stride: lower is more economical. `ground_contact_time_ms`: shorter is usually faster. Running form changes with pace, so compare it only at a similar pace. A value that is missing was not recorded: say so, never estimate it.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "workout_id": ["type": "string", "description": "The `workout_id` of a completed workout from get_workouts (status completed)."]
                    ],
                    "required": ["workout_id"]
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
        case "get_pace_curve":
            return paceCurve(arguments: arguments)
        case "analyze_workout":
            return analyzeWorkout(arguments: arguments)
        case "get_metric_history":
            return await metricHistory(arguments: arguments)
        case "set_performance_metric":
            return setPerformanceMetric(arguments: arguments)
        default:
            return "Unknown read tool: \(name)"
        }
    }

    private struct InvalidInput: Error { let message: String }

    /// The curve tools' `start_date` (required) and `end_date` (today when absent).
    private func dateRange(_ arguments: [String: Any]) throws(InvalidInput) -> (start: Date, end: Date) {
        guard let startStr = arguments["start_date"] as? String,
              let start = DateFormatter.ymd.date(from: startStr) else {
            throw InvalidInput(message: "✗ Error: start_date must be a YYYY-MM-DD date.")
        }
        var end = Date()
        if let endStr = arguments["end_date"] as? String {
            guard let parsed = DateFormatter.ymd.date(from: endStr) else {
                throw InvalidInput(message: "✗ Error: end_date must be a YYYY-MM-DD date.")
            }
            end = parsed
        }
        guard start <= end else { throw InvalidInput(message: "✗ Error: start_date must be on or before end_date.") }
        return (start, end)
    }

    private func paceCurve(arguments: [String: Any]) -> String {
        let start: Date, end: Date
        do { (start, end) = try dateRange(arguments) } catch { return error.message }
        let curve = TrainingDataStore.shared.paceCurve(from: start, to: end)
        var out: [String: Any] = [
            "period": ["start": DateFormatter.ymd.string(from: start), "end": DateFormatter.ymd.string(from: end)],
            "best_times": curve.points.map { p in
                ["distance": PaceCurve.distanceLabel(p.meters),
                 "time": MMSS.elapsed(p.seconds),
                 "pace_per_km": MMSS.format(p.secondsPerKm),
                 "run": p.activityName,
                 "workout_id": p.activityId,
                 "date": DateFormatter.ymd.string(from: p.date)]
            },
        ]
        let notLoaded = curve.notLoaded.values.reduce(0, +), leftOut = curve.leftOut.values.reduce(0, +)
        if notLoaded > 0 { out["runs_not_loaded"] = notLoaded }
        if leftOut > 0 { out["runs_not_counted"] = leftOut }
        return String(compactJSON: out)
    }

    private func analyzeWorkout(arguments: [String: Any]) -> String {
        guard let id = Coerce.string(arguments["workout_id"]), !id.isEmpty else {
            return "✗ Error: workout_id is required."
        }
        guard let record = TrainingDataStore.shared.activity(id: id) else {
            return "✗ No completed workout found for id \(id). List it with get_workouts (status completed) first."
        }
        let legs = record.segments
        guard !legs.isEmpty else {
            return String(compactJSON: CoachActivityProjection.analysis(
                record.details, streams: record.streamsData, tss: record.tss, tssBasis: record.tssBasis))
        }
        var out = CoachActivityProjection.summary(record.details, tss: record.tss, tssBasis: record.tssBasis)
        out["legs"] = legs.map { leg in
            var row = CoachActivityProjection.analysis(leg.details, streams: leg.streamsData, tss: leg.tss, tssBasis: leg.tssBasis)
            row["workout_id"] = nil
            return row
        }
        return String(compactJSON: out)
    }

    private func powerCurve(arguments: [String: Any]) -> String {
        let start: Date, end: Date
        do { (start, end) = try dateRange(arguments) } catch { return error.message }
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

    private func metricHistory(arguments: [String: Any]) async -> String {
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
        var entries: [[String: Any]] = []
        for metric in metrics { entries.append(await metricEntry(metric, start: start, end: end)) }
        return String(compactJSON: [
            "period": ["start": DateFormatter.ymd.string(from: start), "end": DateFormatter.ymd.string(from: end)],
            "metrics": entries
        ])
    }

    /// One metric's response entry. `current` comes from the full series so a
    /// marker that last changed before the window still reports its live value;
    /// summary + history come from the window.
    private func metricEntry(_ metric: PerformanceMetric, start: Date, end: Date) async -> [String: Any] {
        var entry: [String: Any] = ["metric": metric.key]
        if !metric.unit.isEmpty { entry["unit"] = metric.unit }
        let all = await TrainingDataStore.shared.metricHistory(metric.key)
        guard !all.isEmpty else {
            entry["history"] = "no stored values — the athlete's sources have never reported this marker"
            return entry
        }
        entry["current"] = currentLine(metric, series: all)
        // A derived threshold must never read back as a measurement.
        if all.last?.isEstimated == true, let note = metric.estimateNote { entry["basis"] = note }
        // To the end of the last day: an estimate's final point carries the time it was resolved.
        let windowEnd = Calendar.current.dateInterval(of: .day, for: end)!.end
        let window = all.filter { $0.date >= start && $0.date < windowEnd }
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
