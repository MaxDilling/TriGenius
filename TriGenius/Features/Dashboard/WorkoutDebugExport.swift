import Foundation

// MARK: - Debug export
//
// A full JSON dump of the stored record — both plan and completed sections,
// the raw `details`, the parsed structure, the threshold snapshot the TSS was
// scored against (as of the activity's own date), and a read-only re-run of
// the scorer. Enough to reproduce/recheck the TSS + PMC algorithms offline.

enum WorkoutDebugExport {
    static func file(for record: WorkoutRecord) async throws -> URL {
        let details = record.details
        let iso = ISO8601DateFormatter()
        var dump: [String: Any] = [
            "id": record.id,
            "source": record.source,
            "sport": record.sport,
            "name": record.name,
            "date": iso.string(from: record.date),
            "is_planned": record.isPlanned,
            "is_completed": record.isCompleted,
        ]
        if let minute = record.startMinute { dump["start_minute"] = minute }
        if !record.externalRefs.isEmpty { dump["external_refs"] = record.externalRefs }

        if record.isPlanned {
            var planned: [String: Any] = [
                "target_duration_minutes": record.targetDurationMinutes,
                "target_distance_meters": record.targetDistanceMeters,
                "notes": record.notes,
            ]
            if let tss = record.targetTSS { planned["target_tss"] = tss }
            if let pool = record.poolLengthMeters { planned["pool_length_meters"] = pool }
            if !record.deloadState.isEmpty { planned["deload"] = record.deloadState }
            if let steps = try? JSONSerialization.jsonObject(with: Data(record.stepsJSON.utf8)) {
                planned["steps"] = steps
            }
            dump["planned"] = planned
        }

        if record.isCompleted {
            var completed: [String: Any] = [
                "duration_minutes": record.durationMinutes,
                "distance_km": record.distanceKm,
            ]
            if let tss = record.tss { completed["tss"] = tss }
            dump["completed"] = completed
        }

        dump["details"] = details

        let snapshot = TrainingDataStore.shared.performanceHistory().snapshot(asOf: record.date)
        dump["performance_snapshot_asof"] = snapshotDict(snapshot)
        let recomputed = TSSCalculator.compute(details: details, snapshot: snapshot,
                                               heartRate: record.storedHeartRateSamples)
        var tssDump: [String: Any] = [:]
        if let value = recomputed.tss { tssDump["tss"] = value }
        if let basis = recomputed.basis?.label { tssDump["basis"] = basis }
        dump["recomputed_tss"] = tssDump

        // Live speed-stream provenance for a run — the exact (value, seconds) samples
        // the normalizer saw plus the staged result, recomputed for this workout from
        // either source so the algorithm can be rechecked offline (no log correlation).
        if SportFamily(sportKey: record.sport) == .run {
            if record.source == "healthkit",
               let diag = await HealthKitService.shared.speedStreamDiagnostics(forWorkoutID: details["id"] as? String ?? TrainingDataStore.rawId(record.id)) {
                dump["debug_speed_stream"] = diag
            } else if record.source == "garmin",
                      let diag = await GarminService.shared.speedStreamDiagnostics(activityId: TrainingDataStore.rawId(record.id)) {
                dump["debug_speed_stream"] = diag
            }
        }

        let data = try JSONSerialization.data(withJSONObject: dump, options: [.prettyPrinted, .sortedKeys])
        let filename = "workout_\(record.source)_\(Int(record.date.timeIntervalSince1970)).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url)
        return url
    }

    private static func snapshotDict(_ s: PerformanceSnapshot) -> [String: Any] {
        var d: [String: Any] = [:]
        if let v = s.cyclingFTP {
            d["cycling_ftp_w"] = v
            d["cycling_ftp_is_estimated"] = s.cyclingFTPIsEstimated
        }
        if let v = s.runningFTP { d["running_ftp_w"] = v }
        if let v = s.cssPaceSeconds { d["css_pace_s_per_100m"] = v }
        if let v = s.lactateThrHR {
            d["lactate_thr_hr_bpm"] = v
            d["lactate_thr_hr_is_estimated"] = s.lactateThrHRIsEstimated
            d["lactate_thr_hr_confidence"] = s.lactateThrHRConfidence.rawValue
        }
        if let v = s.maxHR { d["max_hr_bpm"] = v }
        if let v = s.lactateThrPaceSeconds { d["lactate_thr_pace_s_per_km"] = v }
        if let v = s.vo2maxRunning { d["vo2max_running"] = v }
        if let v = s.vo2maxCycling { d["vo2max_cycling"] = v }
        if let v = s.criticalPower { d["critical_power_w"] = v }
        if let v = s.wPrimeKJ { d["w_prime_kj"] = v }
        if let v = s.weightKg { d["weight_kg"] = v }
        return d
    }
}
