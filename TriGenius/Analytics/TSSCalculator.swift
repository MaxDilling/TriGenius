import Foundation

// MARK: - TSS Calculator (the single place completed-activity TSS is computed)
//
// Replaces Garmin's EPOC `activityTrainingLoad` with a TrainingPeaks-style TSS,
// validated offline in `ref/tss_lab/` (bike power-TSS reproduces Garmin's cycling
// TSS within ~2 on two athletes; run pace-TSS matches an independent run-power
// reference R²0.97). Computed once at ingest and cached on `WorkoutRecord.tss`.
//
// Brand-agnostic by design: it reads ONLY the normalized `detailsJSON` schema
// (below) plus the athlete's `PerformanceSnapshot`. A new watch brand just has to
// fill the same detailsJSON keys — no change here.
//
//   REQUIRED detailsJSON KEYS (the abstraction contract):
//     sport: String                         · duration_minutes: Number
//     hr_zones_seconds: {z1…z5: seconds}    (HR fallback)
//     cycling.normalized_power_w: Number    (bike)
//     running.normalized_pace_s_per_km: Number   (run; normalized, grade-adjusted NGP)
//     swimming.cleaned_distance_m: Number   · swimming.swim_time_s: Number  (swim;
//         swim_time_s falls back to duration_minutes when no per-length data exists)
//
// Dispatch: bike → power, run/swim → pace, everything else → HR zone-load. Each
// path falls back to HR zone-load when its inputs/thresholds are missing.

nonisolated enum TSSCalculator {

    /// How a completed activity's TSS was derived — so the UI can tell the athlete
    /// where the number came from. Mirrors the dispatch in `compute(details:snapshot:)`,
    /// except `entered`: the athlete's own number (`TrainingDataStore.overrideTSS`).
    enum Basis {
        case power, runPace, swimPace, swimPaceFromDuration, swimDuration, hrLoad, hrZones, entered

        /// Short, athlete-facing provenance label.
        var label: String {
            switch self {
            case .power:                return "normalized power vs FTP"
            case .runPace:              return "normalized pace vs threshold pace"
            case .swimPace:             return "swim pace vs CSS (cleaned distance)"
            case .swimPaceFromDuration: return "swim pace vs CSS (total duration)"
            case .swimDuration:         return "duration × typical swim intensity"
            case .hrLoad:               return "heart-rate load"
            case .hrZones:              return "heart-rate zone load"
            case .entered:              return "entered by the athlete"
            }
        }
    }

    static func tss(details: [String: Any], snapshot: PerformanceSnapshot,
                    heartRate: [NormalizedStream.Sample] = []) -> Double? {
        compute(details: details, snapshot: snapshot, heartRate: heartRate).tss
    }

    /// The TSS value plus how it was derived. `basis` is nil only when no number
    /// could be produced at all (no usable inputs).
    static func compute(details: [String: Any], snapshot: PerformanceSnapshot,
                        heartRate: [NormalizedStream.Sample] = []) -> (tss: Double?, basis: Basis?) {
        let family = SportFamily(sportKey: details["sport"] as? String ?? "other")
        let hours = (Coerce.double(details["duration_minutes"]) ?? 0) / 60.0
        guard hours > 0 else { return (nil, nil) }

        switch family {
        case .bike:
            if let t = powerTSS(details, ftp: snapshot.cyclingFTP, hours: hours) { return (t, .power) }
        case .run:
            if let t = runPaceTSS(details, thresholdPace: snapshot.lactateThrPaceSeconds, hours: hours) { return (t, .runPace) }
        case .swim:
            // Swim resolves either to a CSS-paced score or a duration floor.
            if let (t, basis) = swimResult(details, css: snapshot.cssPaceSeconds, fallbackHours: hours) {
                return (t, basis)
            }
        case .strength, .other:
            break
        }
        // Fallback for any path with missing inputs. The stream scores each reading at
        // the heart rate actually recorded; the zone buckets are all a row stored before
        // histograms existed can offer, and they read high (see `hrLoadTSS`).
        if let t = hrLoadTSS(heartRate, lthr: snapshot.thresholdHR(for: family)) { return (t, .hrLoad) }
        if let t = hrZoneTSS(details) { return (t, .hrZones) }
        return (nil, nil)
    }

    // MARK: Power (bike)

    private static func powerTSS(_ details: [String: Any], ftp: Int?, hours: Double) -> Double? {
        guard let ftp, ftp > 0,
              let np = Coerce.double(sub(details, "cycling")?["normalized_power_w"]), np > 0
        else { return nil }
        let intensity = clamp(np / Double(ftp))
        return round(intensity * intensity * hours * 100)
    }

    // MARK: Pace (run / swim)

    private static func runPaceTSS(_ details: [String: Any], thresholdPace: Double?, hours: Double) -> Double? {
        guard let thresholdPace, thresholdPace > 0,
              let pace = Coerce.double(sub(details, "running")?["normalized_pace_s_per_km"]), pace > 0
        else { return nil }
        let intensity = clamp(thresholdPace / pace)        // faster pace → higher IF
        return round(intensity * intensity * hours * 100)
    }

    /// Swim sTSS from the resolved distance + active swim time — falling back to
    /// the total duration when no per-length data produced a swim time (open water
    /// has no wall rests, so duration ≈ swim time) — with a duration floor so slow
    /// technique sessions aren't under-scored. Returns the value plus whether the
    /// CSS pace drove it (`.swimPace` / `.swimPaceFromDuration`) or the floor did
    /// (`.swimDuration`).
    private static func swimResult(_ details: [String: Any], css: Double?, fallbackHours: Double) -> (Double, Basis)? {
        let swim = sub(details, "swimming")
        let swimTime = Coerce.double(swim?["swim_time_s"])
        // Effective (resolved manual/cleaned/Garmin) distance — set by TSSScoring.
        let distance = Coerce.double(details["distance_km"]).map { $0 * 1000 }
        let hours = (swimTime ?? fallbackHours * 3600) / 3600.0
        guard hours > 0 else { return nil }
        let floor = TSSConstants.swimDefaultIF * TSSConstants.swimDefaultIF * hours * 100

        guard let css, css > 0, let distance, distance > 0
        else { return (round(floor), .swimDuration) }      // floor-only
        let pace = hours * 3600 / (distance / 100.0)       // sec / 100 m
        let intensity = clamp(css / pace)
        let value = round(max(intensity * intensity * hours * 100, floor))
        // If the floor dominated, the CSS pace didn't actually drive the score.
        guard value > round(floor) else { return (value, .swimDuration) }
        return (value, swimTime != nil ? .swimPace : .swimPaceFromDuration)
    }

    // MARK: HR zone-load (fallback)

    /// Heart-rate load from the reading itself: `Σ (HR/LTHR)² · seconds`, on the same
    /// TrainingPeaks scale (1 h at threshold = 100) and the same calibration.
    ///
    /// The zone form below charges every second of zone 1 at its midpoint, 0.74 × LTHR,
    /// and zone 1 is unbounded below — so a watch left running scores its stationary
    /// minutes as easy riding. On 205 real activities the zone form never scored *under*
    /// this one and over-scored by more than 25 % on 53 of them, all with a true zone-1
    /// mean near 0.55 × LTHR. Against Garmin's own power TSS on 151 rides carrying both,
    /// this form fits at scale 0.769 — the shipped constant — with a median absolute
    /// error of 8.9 TSS against the zone form's 12.7.
    private static func hrLoadTSS(_ samples: [NormalizedStream.Sample], lthr: Int?) -> Double? {
        guard let lthr, lthr > 0, !samples.isEmpty else { return nil }
        var load = 0.0
        for s in samples where s.value > 0 && s.seconds > 0 {
            let frac = s.value / Double(lthr)
            load += frac * frac * (s.seconds / 3600.0) * 100
        }
        guard load > 0 else { return nil }
        return round(load * TSSConstants.hrZoneLoadScale)
    }

    private static func hrZoneTSS(_ details: [String: Any]) -> Double? {
        guard let zones = details["hr_zones_seconds"] as? [String: Any],
              HRZones.isThresholdModel(ZoneDistribution.zoneBounds(details: details, metric: .heartRate))
        else { return nil }
        var load = 0.0
        var any = false
        for (i, frac) in TSSConstants.hrZoneMidFractionOfLTHR.enumerated() {
            guard let secs = Coerce.double(zones["z\(i + 1)"]), secs > 0 else { continue }
            any = true
            load += frac * frac * (secs / 3600.0) * 100
        }
        guard any else { return nil }
        return round(load * TSSConstants.hrZoneLoadScale)
    }

    // MARK: Helpers

    private static func sub(_ d: [String: Any], _ key: String) -> [String: Any]? {
        d[key] as? [String: Any]
    }

    private static func clamp(_ v: Double) -> Double {
        min(max(v, TSSConstants.ifRange.lowerBound), TSSConstants.ifRange.upperBound)
    }
}
