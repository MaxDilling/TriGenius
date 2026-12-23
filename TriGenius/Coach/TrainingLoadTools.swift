import Foundation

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

}
