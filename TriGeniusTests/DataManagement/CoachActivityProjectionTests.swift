import Testing
import Foundation
@testable import TriGenius

// Pins the lean coach-facing activity projection: the whitelist keeps the TSS
// inputs + glanceable metrics, injects tss/tss_basis, and drops the heavy swim
// per-lap arrays + noise. `detail` re-attaches the per-lap breakdown.

private let swim: [String: Any] = [
    "id": "g:1", "name": "Pool Swim", "date": "2026-06-20", "time": "07:00",
    "sport": "swimming", "duration_minutes": 30, "distance_km": 1.5,
    "avg_hr": 130, "max_hr": 150, "calories": 300, "location": "Hallenbad",
    "swimming": [
        "pool_length_m": 25, "total_lengths": 60, "avg_pace_per_100m": "2:00",
        "avg_swolf": 38, "avg_strokes_per_length": 18,
        "garmin_distance_m": 1500, "cleaned_distance_m": 1500, "swim_time_s": 1700,
        "intervals": [["interval": 1, "distance_m": 100], ["interval": 2, "distance_m": 100]],
        "lengths": [["d": 30, "s": 18, "m": 25]],
    ],
]

@Test func summary_dropsNoiseAndSwimArrays() {
    let out = CoachActivityProjection.summary(swim, tss: 42, tssBasis: "swim pace vs CSS (cleaned distance)")
    #expect(out["tss"] as? Double == 42)
    #expect(out["tss_basis"] as? String == "swim pace vs CSS (cleaned distance)")
    #expect(out["calories"] == nil)
    #expect(out["location"] == nil)
    let sub = out["swimming"] as? [String: Any]
    #expect(sub?["avg_pace_per_100m"] as? String == "2:00")
    #expect(sub?["intervals"] == nil)
    #expect(sub?["lengths"] == nil)
    #expect(sub?["garmin_distance_m"] == nil)
    #expect(sub?["swim_time_s"] == nil)
}

@Test func summary_omitsTSSWhenNil() {
    let out = CoachActivityProjection.summary(swim, tss: nil, tssBasis: nil)
    #expect(out["tss"] == nil)
    #expect(out["tss_basis"] == nil)
}

@Test func detail_reattachesIntervals() {
    let out = CoachActivityProjection.detail(swim, tss: 42, tssBasis: nil)
    let sub = out["swimming"] as? [String: Any]
    #expect((sub?["intervals"] as? [[String: Any]])?.count == 2)
    #expect(sub?["lengths"] == nil)   // compute-only, stays out even in detail
}

@Test func detail_dropsPerIntervalGarminProvenance() {
    var withProvenance = swim
    var swimming = withProvenance["swimming"] as? [String: Any] ?? [:]
    swimming["intervals"] = [["interval": 1, "distance_m": 100, "garmin_distance_m": 75, "garmin_lengths": 3]]
    withProvenance["swimming"] = swimming
    let out = CoachActivityProjection.detail(withProvenance, tss: 42, tssBasis: nil)
    let interval = ((out["swimming"] as? [String: Any])?["intervals"] as? [[String: Any]])?.first
    #expect(interval?["distance_m"] as? Int == 100)
    #expect(interval?["garmin_distance_m"] == nil)
    #expect(interval?["garmin_lengths"] == nil)
}

@Test func summary_runKeepsNormalizedPaceDropsBest() {
    let run: [String: Any] = [
        "id": "g:2", "sport": "running", "duration_minutes": 50, "distance_km": 10,
        "running": ["normalized_pace_s_per_km": 300, "avg_pace_min_km": "5:05",
                    "best_pace_min_km": "4:30", "avg_cadence_spm": 178, "steps": 9000],
    ]
    let out = CoachActivityProjection.summary(run, tss: 60, tssBasis: "normalized pace vs threshold pace")
    let sub = out["running"] as? [String: Any]
    #expect(sub?["normalized_pace_s_per_km"] as? Int == 300)
    #expect(sub?["best_pace_min_km"] == nil)
    #expect(sub?["steps"] == nil)
}

@Test func summary_strengthWithSetsHasPointsInPlaceOfTSS() {
    // A warm-up at 40 of 100 kg and two hard sets: 2 × 3 points.
    let gym: [String: Any] = [
        "id": "g:3", "sport": "strength_training", "duration_minutes": 40,
        "strength": ["exercises": [["exercise_id": "back_squat", "sets": [
            ["reps": 8, "weight_kg": 40], ["reps": 5, "weight_kg": 100], ["reps": 5, "weight_kg": 100]]]]],
    ]
    let out = CoachActivityProjection.summary(gym, tss: 18, tssBasis: "HR zones")
    #expect(out["hard_sets"] as? Int == 2)
    #expect(out["fitness_part"] == nil)
    #expect(out["strength_points"] as? Int == 6)
    #expect(out["tss"] == nil)
    #expect(out["tss_basis"] == nil)
}

@Test func summary_strengthWithoutSetsNamesThePartItsTSSCountsIn() {
    let gym: [String: Any] = ["id": "g:4", "sport": "strength_training", "duration_minutes": 40]
    let out = CoachActivityProjection.summary(gym, tss: 18, tssBasis: "heart-rate load")
    #expect(out["tss"] as? Double == 18)
    #expect(out["tss_basis"] as? String == "heart-rate load")
    #expect(out["fitness_part"] as? String == "strength")
}

// MARK: Analysis

@Test func analysis_reportsARunsHalvesAndSplits() {
    // 40 min at 4 m/s, heart rate 140 then 147: each heartbeat gives 1 − 140 / 147 less.
    let seconds = 2401
    func samples(_ value: (Int) -> Double) -> [(offset: Double, value: Double)] { (0..<seconds).map { (Double($0), value($0)) } }
    let streams = WorkoutStreams.encode(spanSeconds: Double(seconds), metrics: [
        .distance: samples { Double($0) * 4 }, .heartRate: samples { $0 < 1200 ? 140 : 147 },
        .cadence: samples { _ in 168 }, .verticalOscillation: samples { _ in 8.5 }, .strideLength: samples { _ in 100 },
        .groundContactTime: samples { _ in 250 },
    ])
    let run: [String: Any] = ["id": "g:2", "sport": "running", "running": ["pace_zones_seconds": ["z1": 2400]]]
    let out = CoachActivityProjection.analysis(run, streams: streams, tss: 50, tssBasis: nil)
    let first = out["first_half"] as? [String: Any]
    #expect(first?["pace_per_km"] as? String == "4:10")
    #expect(first?["vertical_oscillation_cm"] as? Double == 8.5)
    #expect(first?["vertical_ratio_pct"] as? Double == 8.5)
    #expect(first?["ground_contact_time_ms"] as? Int == 250)
    let splits = out["splits"] as? [[String: Any]]
    #expect(splits?.count == 10)
    #expect(splits?.last?["to_km"] as? Double == 9.6)
    #expect(splits?.first?["stride_length_cm"] == nil)
    #expect(out["heart_rate_drift_pct"] as? Double == 4.8)
    #expect((out["running"] as? [String: Any])?["pace_zones_seconds"] != nil)
    #expect(out["note"] == nil)
}

@Test func analysis_listsASwimsIntervalsLean() {
    var pool = swim
    pool["swimming"] = ["intervals": [
        ["interval": 1, "is_rest": false, "distance_m": 100, "swolf": NSNull(), "calories": 9, "avg_hr": 130],
        ["interval": "Rest", "is_rest": true, "distance_m": 0, "time_formatted": "0:30.0", "avg_hr": 115],
    ]]
    let out = CoachActivityProjection.analysis(pool, streams: Data(), tss: nil, tssBasis: nil)
    let rows = (out["swimming"] as? [String: Any])?["intervals"] as? [[String: Any]]
    #expect(rows?.map { $0.keys.sorted() } == [["avg_hr", "distance_m", "interval"], ["avg_hr", "interval", "time_formatted"]])
}

@Test func analysis_saysWhatARunWithoutARecordingLacks() {
    let run: [String: Any] = ["id": "g:2", "sport": "running"]
    #expect(CoachActivityProjection.analysis(run, streams: Data(), tss: nil, tssBasis: nil)["note"] != nil)
    let old = WorkoutStreams.encode(spanSeconds: 60, metrics: [.heartRate: [(0, 120), (59, 130)]])
    let out = CoachActivityProjection.analysis(run, streams: old, tss: nil, tssBasis: nil)
    #expect(out["note"] != nil)
    #expect(out["splits"] == nil)
    #expect(CoachActivityProjection.analysis(swim, streams: old, tss: nil, tssBasis: nil)["note"] == nil)
}
