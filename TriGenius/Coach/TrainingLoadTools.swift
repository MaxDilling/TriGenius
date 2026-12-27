import Foundation

// MARK: - Training Load Tool Handler
//
// Always-on and source-agnostic: the injury-relevant *derived* layer on top of
// the local store — `TrainingLoadAnalytics` for volume and load, `TissueLoadModel`
// (as `CoachTissueContext`) for the structural side — so it reads the same
// whether activities came from Garmin or Apple Health. Replaces Garmin's
// `get_training_status` (which returned a single, Garmin-only ACWR number — the
// framing INJURIES.MD / CYCLING.md §5 explicitly advise against).

@MainActor
final class TrainingLoadToolHandler: CoachToolHandler {

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "get_training_load",
                description: "Source-agnostic training-load & injury-risk summary derived from stored activities (works for both Garmin and Apple Health). Per sport: weekly volume and week-over-week ramp rate, longest session in the last 7 days vs the prior 30-day longest (the long-session progression check), long-session share of weekly volume, and average sessions/week. Plus acute (ATL, 7d) and chronic (CTL, 42d) load reported SEPARATELY with a week-over-week TSS step change — deliberately not a single ACWR ratio. For an athlete who trains strength, CTL, ATL and TSB are the sum of `endurance_part` (from TSS) and `strength_part` (from strength points: 3 per hard set). Strength points are not TSS: never add them to a TSS number. A strength session without recorded sets has no points: its TSS from heart rate counts in `strength_part` instead and is listed as `current_week_strength_tss_from_heart_rate` / `prior_week_strength_tss_from_heart_rate`, or as `current_week_strength_tss_entered` / `prior_week_strength_tss_entered` when the athlete entered it; `current_week_tss` and `prior_week_tss` are endurance only. Compare the season plan, a race's target CTL and the ramp rate with the total when `get_atp` says `strength_in_plan: true`, else with `endurance_part` only. For what fitness means on race day use `endurance_part`. `strength_volume` (only with recorded strength sets) counts this week's hard sets per muscle so far against the athlete's own average of the last 4 full weeks (a primary muscle counts 1, a secondary one 0.5), and pushing against pulling sets. It is training volume; whether a muscle is recovered is `get_tissue_load`. Use it to judge ramp/overload and long-session spikes before adjusting the plan.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "weeks": ["type": "integer", "description": "How many recent weeks to analyse (3–12). Default 6."]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "get_tissue_load",
                description: "Structural load per tissue group (muscle and tendon), computed by the app from completed and planned sessions, strength included. With `group`: that group in detail. Without: every group that is not clear today or has a planned conflict in `groups`, the names of all others in `clear_today`. Levels: 0 fresh, 1 light, 2 moderate, 3 loaded, 4 heavy; 0–1 means clear for hard work. `muscle_levels` / `tendon_levels` hold one morning level per day, starting today. `clear_on` is the first day the group is clear; when absent, it does not clear within the days shown. `drivers` are the past sessions that loaded it, `planned_affecting` the coming ones; `conflict: true` marks a planned load spike above the group's 30-day peak.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "group": ["type": "string", "enum": TissueGroup.allCases.map(\.rawValue), "description": "One tissue group. Omit for the overview."]
                    ],
                    "required": []
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        switch name {
        case "get_training_load": return trainingLoad(arguments)
        case "get_tissue_load": return try tissueLoad(arguments)
        default: return "Unknown training-load tool: \(name)"
        }
    }

    private func tissueLoad(_ arguments: [String: Any]) throws -> String {
        let input = TissueCardModel.Input.live(atpPlan: ATPEngine.current()).input
        guard input.sessionCount > 0 else {
            return "No tissue-load data yet — no recent session loads a tissue group. Sync activities first."
        }
        if let name = arguments["group"] as? String {
            guard let group = TissueGroup(rawValue: name) else {
                return "Unknown group '\(name)'. Use one of: \(TissueGroup.allCases.map(\.rawValue).joined(separator: ", "))."
            }
            guard let context = CoachTissueContext.make(group: group, input: input) else {
                return "No tissue-load data for \(name)."
            }
            return String(compactJSON: try Self.json(context))
        }
        let conflicting = Set(input.conflicts.map(\.group))
        let (listed, clear) = input.forecasts.reduce(into: ([TissueGroup](), [String]())) { lists, forecast in
            if TissueLogic.clearDay(forecast) == 0, !conflicting.contains(forecast.group) {
                lists.1.append(forecast.group.rawValue)
            } else {
                lists.0.append(forecast.group)
            }
        }
        return String(compactJSON: [
            "groups": try listed.compactMap { CoachTissueContext.make(group: $0, input: input) }.map(Self.json),
            "clear_today": clear
        ])
    }

    private static func json(_ context: CoachTissueContext) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(context))
    }

    private func trainingLoad(_ arguments: [String: Any]) -> String {
        let weeks = min(max((arguments["weeks"] as? Int) ?? 6, 3), 12)
        let summary = TrainingLoadAnalytics.summary(weeks: weeks)
        guard summary.hasData else {
            return "No training-load data yet — the local activity history is empty. Sync activities first."
        }
        var out = Self.dict(from: summary)
        out["strength_volume"] = TrainingDataStore.shared.muscleVolume().map(Self.dict)
        return String(compactJSON: out)
    }

    private static func dict(from volume: MuscleVolume) -> [String: Any] {
        var muscles: [String: Any] = [:]
        for row in volume.rows where row.sets > 0 || row.average > 0 {
            muscles[row.muscle.rawValue.lowercased()] = ["this_week": round1(row.sets), "weekly_avg_4wk": round1(row.average)]
        }
        return [
            "hard_sets_per_muscle": muscles,
            "push_pull_sets": [
                "push_this_week": round1(volume.balance.push), "pull_this_week": round1(volume.balance.pull),
                "push_weekly_avg_4wk": round1(volume.averageBalance.push), "pull_weekly_avg_4wk": round1(volume.averageBalance.pull)
            ],
            "sets_of_unknown_muscle_this_week": volume.unassignedSets
        ]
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
            var load: [String: Any] = [
                "fatigue_atl_7d": round1(l.today.atl),
                "fitness_ctl_42d": round1(l.today.ctl),
                "form_tsb": round1(l.today.tsb),
                "current_week_tss": round1(l.currentWeek.tss),
                "prior_week_tss": round1(l.priorWeek.tss),
                "week_over_week_tss_delta": round1(l.currentWeek.tss - l.priorWeek.tss),
                "note": "Acute (ATL) and chronic (CTL) are reported separately on purpose — do not collapse into an ACWR gate (Impellizzeri 2020/21). Watch for step changes."
            ]
            if l.today.showsStrength {
                load["endurance_part"] = partDict(l.today.endurance)
                load["strength_part"] = partDict(l.today.strength)
                load["current_week_strength_points"] = round1(l.currentWeek.strengthPoints)
                load["prior_week_strength_points"] = round1(l.priorWeek.strengthPoints)
            }
            // Not only from `showsStrength` on: this TSS is in the totals either way.
            if l.currentWeek.strengthTSS + l.priorWeek.strengthTSS > 0 {
                load["current_week_strength_tss_from_heart_rate"] = round1(l.currentWeek.strengthTSS)
                load["prior_week_strength_tss_from_heart_rate"] = round1(l.priorWeek.strengthTSS)
            }
            if l.currentWeek.enteredStrengthTSS + l.priorWeek.enteredStrengthTSS > 0 {
                load["current_week_strength_tss_entered"] = round1(l.currentWeek.enteredStrengthTSS)
                load["prior_week_strength_tss_entered"] = round1(l.priorWeek.enteredStrengthTSS)
            }
            out["load"] = load
        }
        return out
    }

    private static func partDict(_ v: PMCValues) -> [String: Any] {
        ["fatigue_atl_7d": round1(v.atl), "fitness_ctl_42d": round1(v.ctl), "form_tsb": round1(v.tsb)]
    }

    private static func longestDict(_ s: LongestSession) -> [String: Any] {
        [
            "distance_km": round1(s.distanceKm),
            "duration_minutes": round1(s.durationMinutes),
            "date": DateFormatter.ymd.string(from: s.date),
            "name": s.name
        ]
    }

}
