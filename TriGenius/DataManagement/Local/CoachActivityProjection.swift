// CoachActivityProjection.swift
//
// Projects a stored activity's rich `detailsJSON` down to the lean, TSS-focused
// view the coach actually needs. Source-agnostic by construction: it reads the
// shared schema both Garmin and HealthKit write, so a field is dropped/kept the
// same way regardless of where the workout came from.
//
// `summary` is the default `get_workouts` payload — the whitelist below drops
// per-lap swim arrays, calorie/EPOC noise and computation-only keys, injects
// `tss` + `tss_basis` (which live on `WorkoutRecord`, not in `detailsJSON`) — for a
// strength session with recorded sets `hard_sets` + `strength_points` instead — and
// condenses recorded strength sets to one line per exercise — what the coach
// progresses the next session's weights from.
// `detail` adds the per-lap breakdown for a single requested workout, `analysis` what
// `WorkoutAnalysis` reads out of its streams.

import Foundation

nonisolated enum CoachActivityProjection {

    /// Top-level keys kept for every sport. `tss` / `tss_basis` are injected from
    /// the record (omitted when nil); `feel` / `rpe` / `notes` appear only when the
    /// athlete recorded them.
    private static let commonKeys = [
        "id", "name", "date", "time", "sport",
        "duration_minutes", "distance_km", "avg_hr", "max_hr",
        "elevation_gain_m", "hr_zones_seconds", "feel", "rpe", "notes",
    ]

    /// Per-sport keys kept — the TSS inputs plus the few metrics a coach reads at a
    /// glance. Everything else (max/best values, cadence noise, EPOC, calories,
    /// per-lap arrays, computation-only swim keys) is dropped.
    private static let sportKeys: [String: [String]] = [
        "running":  ["normalized_pace_s_per_km", "avg_pace_min_km", "avg_power_w", "avg_cadence_spm",
                     "avg_vertical_oscillation_cm", "avg_ground_contact_time_ms", "avg_stride_length_cm"],
        "cycling":  ["normalized_power_w", "avg_power_w", "avg_speed_kmh", "avg_cadence_rpm"],
        "swimming": ["pool_length_m", "total_lengths", "avg_pace_per_100m", "avg_swolf", "avg_strokes_per_length"],
    ]

    static func summary(_ details: [String: Any], tss: Double?, tssBasis: String?) -> [String: Any] {
        var out: [String: Any] = [:]
        pick(commonKeys, from: details, into: &out)
        // One id key across both get_workouts sections: completed rows expose
        // `workout_id` too, so every id-taking tool reads the same field.
        if let id = out.removeValue(forKey: "id") { out["workout_id"] = id }
        if let tss { out["tss"] = tss }
        if let tssBasis { out["tss_basis"] = tssBasis }
        for (sport, keys) in sportKeys {
            guard let sub = details[sport] as? [String: Any] else { continue }
            var leanSub: [String: Any] = [:]
            pick(keys, from: sub, into: &leanSub)
            if !leanSub.isEmpty { out[sport] = leanSub }
        }
        // A strength session has no distance; its stored 0 is not a measurement.
        if SportFamily(sportKey: details["sport"] as? String ?? "") == .strength {
            out["distance_km"] = nil
            if tss != nil { out["fitness_part"] = "strength" }
        }
        if let exercises = (details["strength"] as? [String: Any])?["exercises"] as? [[String: Any]], !exercises.isEmpty {
            out["strength"] = ["exercises": StrengthSets.coachLines(performed: exercises)]
            let sets = StrengthSets.rows(performed: exercises)
            out["tss"] = nil
            out["tss_basis"] = nil
            out["fitness_part"] = nil
            out["hard_sets"] = StrengthPoints.hardSets(sets).count
            out["strength_points"] = Int(StrengthPoints.load(tss: 0, strengthSets: sets).strengthPoints)
        }
        return out
    }

    /// Per-interval keys dropped even in `detail`: Garmin's raw per-lap claim
    /// (kept in storage/UI for provenance, alongside the cleaned values the coach
    /// already gets) isn't training-relevant and would just add noise here.
    private static let intervalProvenanceKeys = ["garmin_lengths", "garmin_distance_m"]

    /// The summary plus the per-lap breakdown (swim `intervals`) for a single
    /// drilled-into workout.
    static func detail(_ details: [String: Any], tss: Double?, tssBasis: String?) -> [String: Any] {
        var out = summary(details, tss: tss, tssBasis: tssBasis)
        if let swim = details["swimming"] as? [String: Any],
           let intervals = swim["intervals"] as? [[String: Any]], !intervals.isEmpty {
            var sub = out["swimming"] as? [String: Any] ?? [:]
            sub["intervals"] = intervals.map { $0.filter { !intervalProvenanceKeys.contains($0.key) } }
            out["swimming"] = sub
        }
        return out
    }

    /// The summary of one workout plus its time in every zone model, a swim's intervals and,
    /// for a run or ride, the halves, splits and drift of its recording.
    static func analysis(_ details: [String: Any], streams: Data, tss: Double?, tssBasis: String?) -> [String: Any] {
        var out = summary(details, tss: tss, tssBasis: tssBasis)
        let family = SportFamily(sportKey: details["sport"] as? String ?? "")
        for metric in ZoneMetric.allCases {
            let path = metric.detailsPath
            guard let section = path.section,
                  let zones = (details[section] as? [String: Any])?[path.seconds] as? [String: Any] else { continue }
            out[section] = (out[section] as? [String: Any] ?? [:]).merging([path.seconds: zones]) { $1 }
        }
        if let intervals = (details["swimming"] as? [String: Any])?["intervals"] as? [[String: Any]], !intervals.isEmpty {
            let lean = intervals.map { interval in
                var row: [String: Any] = [:]
                pick(interval["is_rest"] as? Bool == true ? restKeys : intervalKeys, from: interval, into: &row)
                return row
            }
            out["swimming"] = (out["swimming"] as? [String: Any] ?? [:]).merging(["intervals": lean]) { $1 }
        }
        guard family == .run || family == .bike else { return out }
        guard let decoded = WorkoutStreams.decode(streams) else {
            out["note"] = "No second-by-second recording is stored, so there are only averages."
            return out
        }
        let analysis = WorkoutAnalysis(decoded, family: family)
        if analysis.halves.count == 2 {
            out["first_half"] = part(analysis.halves[0], family)
            out["second_half"] = part(analysis.halves[1], family)
        }
        if !analysis.splits.isEmpty {
            out["splits"] = analysis.splits.map { split in
                var row = part(split, family)
                for key in formKeys { row[key] = nil }
                if family == .run { row["to_km"] = split.endMeters.map { ($0 / 10).rounded() / 100 } }
                else { row["to_min"] = Int((split.end / 60).rounded()) }
                return row
            }
        }
        if let drift = analysis.driftPercent { out["heart_rate_drift_pct"] = round1(drift) }
        if family == .run, decoded[.distance] == nil {
            out["note"] = "No distance recording is stored for this run, so there are no splits, no pace per half and no drift."
        }
        return out
    }

    private static let intervalKeys = [
        "interval", "stroke", "distance_m", "time_formatted", "avg_pace_per_100m", "swolf", "strokes_per_length", "avg_hr", "max_hr",
    ]
    private static let restKeys = ["interval", "time_formatted", "avg_hr"]
    private static let formKeys = ["vertical_oscillation_cm", "vertical_ratio_pct", "ground_contact_time_ms", "stride_length_cm"]

    /// One part of a run or ride, only with what was recorded.
    private static func part(_ part: WorkoutAnalysis.Stretch, _ family: SportFamily) -> [String: Any] {
        func whole(_ value: Double?) -> Int? { value.map { Int($0.rounded()) } }
        var out: [String: Any] = [:]
        out["avg_hr"] = whole(part.heartRate)
        out["avg_power_w"] = whole(part.power)
        out["net_elevation_m"] = whole(part.netElevation)
        if family == .run {
            out["pace_per_km"] = part.meters.flatMap { MMSS.pace(speed: $0 / part.seconds, over: 1000) }
            out["cadence_spm"] = whole(part.cadence)
            out["vertical_oscillation_cm"] = part.verticalOscillation.map { round1($0) }
            out["vertical_ratio_pct"] = part.verticalRatio.map { round1($0) }
            out["ground_contact_time_ms"] = whole(part.groundContactTime)
            out["stride_length_cm"] = whole(part.strideLength)
        } else {
            out["speed_kmh"] = part.speed.map { round1($0 * 3.6) }
            out["cadence_rpm"] = whole(part.cadence)
        }
        return out
    }

    private static func pick(_ keys: [String], from src: [String: Any], into dst: inout [String: Any]) {
        for key in keys {
            guard let value = src[key], !(value is NSNull) else { continue }
            dst[key] = value
        }
    }
}
