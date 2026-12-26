import Testing
import Foundation
@testable import TriGenius

// Pins the short text a completed session becomes for the coach: its key figures, how it
// was built and the time per zone, each only when it was recorded.

private let day = DateFormatter.ymd.date(from: "2026-06-20")!

@Test @MainActor func contextLine_rideWithPlanAndPowerZones() {
    let details: [String: Any] = [
        "name": "Threshold", "sport": "cycling", "duration_minutes": 61.6, "distance_km": 30.04, "avg_hr": 148, "rpe": 7,
        "hr_zones_seconds": ["z1": 600], "cycling": ["power_zones_seconds": ["z1": 900, "z2": 0, "z4": 2160]],
    ]
    let steps = """
        [{"type":"warmup","end_condition":"time","duration_seconds":600},
         {"type":"repeat","repeat_count":3,"repeat_steps":[
           {"type":"interval","duration_seconds":720,"target_type":"power","target_low":250,"target_high":265},
           {"type":"recovery","duration_seconds":240}]}]
        """
    #expect(TrainingContext.line(details: details, tss: 71.4, date: day, stepsJSON: steps, thresholds: PerformanceSnapshot()) == """
        - 2026-06-20 Sat · Threshold · cycling · 62 min · 30 km · TSS 71 · avg HR 148 · RPE 7/10
          plan: warmup 10', 3× (interval 12' 250–265 W + recovery 4')
          minutes per power zone: Z1 15, Z4 36
        """)
}

@Test @MainActor func contextLine_unplannedRunHasNoPlan() {
    let details: [String: Any] = ["name": "Easy", "sport": "running", "duration_minutes": 40]
    #expect(TrainingContext.line(details: details, tss: nil, date: day, stepsJSON: "", thresholds: PerformanceSnapshot())
        == "- 2026-06-20 Sat · Easy · running · 40 min")
}

@Test @MainActor func contextSwimSets_countsEqualIntervalsAndSkipsRests() {
    let intervals: [[String: Any]] = [["distance_m": 400], ["is_rest": true], ["distance_m": 50], ["is_rest": true], ["distance_m": 50]]
    #expect(TrainingContext.swimSets(intervals) == "400 m, 2×50 m")
}

@Test @MainActor func contextSection_onlyForTopicsAWorkoutIsBuiltFrom() {
    #expect(TrainingContext.section(forTopic: "injuries") == nil)
    #expect(TrainingContext.section(forTopic: "trainingplan") == nil)
}
