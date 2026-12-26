import Foundation

// MARK: - TSS scoring (shared ingest + recompute path)
//
// Re-derives a completed activity's effective distance and TSS from its stored
// `detailsJSON`, using the current thresholds. Used at ingest (after the data
// source fills detailsJSON) and by the manual distance-override path — so an
// override re-scores in place without re-fetching from the watch; a tuning change
// takes effect on the next per-source re-sync (which re-fetches and re-ingests).
// Brand-agnostic: reads only the detailsJSON schema (see `TSSCalculator`).
//
// Swims are re-cleaned here from their stored per-length data, so changing the
// cleaning constants and recomputing re-derives the corrected distance.

nonisolated enum TSSScoring {

    /// Mutates `details` (swimming.cleaned_distance_m / swim_time_s, distance_km,
    /// time-in-zone) and returns the resolved distance (km) + TSS + how the TSS was
    /// derived (the provenance label surfaced to the athlete/coach; nil when no TSS
    /// was produced). `zoneSamples` are the bucketing input for this unit: the
    /// source's raw stream at ingest, the stored `ZoneHistogram` re-expanded on the
    /// recompute path. Empty leaves the zones already in `details` standing.
    static func score(_ details: inout [String: Any], snapshot: PerformanceSnapshot,
                      zoneSamples: ZoneSamples) -> (distanceKm: Double, tss: Double?, basis: String?) {
        // 1. Swim: re-clean from the stored active lengths.
        if var swimming = details["swimming"] as? [String: Any],
           let pool = Coerce.double(swimming["pool_length_m"]), pool > 0,
           let raw = swimming["lengths"] as? [[String: Any]], !raw.isEmpty {
            if let cleaned = SwimLengthCleaner.clean(SwimLengthCleaner.lengths(from: raw), poolLengthMeters: pool) {
                swimming["cleaned_distance_m"] = round1(Double(cleaned.cleanedLengthCount) * pool)
                swimming["swim_time_s"] = round1(cleaned.swimTimeSeconds)
                // Overrides Garmin's raw activeLengths so the coach's compact
                // summary (`total_lengths`) agrees with the Lengths card.
                swimming["total_lengths"] = cleaned.cleanedLengthCount
                details["swimming"] = swimming
            }
        }

        // 2. Effective distance: manual override → cleaned → Garmin → existing.
        let swimming = details["swimming"] as? [String: Any]
        let manual: Double? = Coerce.double(details["manual_distance_m"])
        let cleaned: Double? = swimming.flatMap { Coerce.double($0["cleaned_distance_m"]) }
        let garmin: Double? = swimming.flatMap { Coerce.double($0["garmin_distance_m"]) }
        let existing: Double = (Coerce.double(details["distance_km"]) ?? 0) * 1000
        let effectiveM: Double = manual ?? cleaned ?? garmin ?? existing
        let distanceKm = round2(effectiveM / 1000)
        details["distance_km"] = distanceKm

        // 3. Time in zone, bucketed from the source's raw streams against this date's
        // thresholds — one model for every source (`ZoneBucketing`).
        ZoneBucketing.apply(zoneSamples, to: &details, snapshot: snapshot)

        // 4. TSS from the resolved details + current thresholds.
        let (tss, basis) = TSSCalculator.compute(details: details, snapshot: snapshot,
                                                 heartRate: zoneSamples[.heartRate] ?? [])
        return (distanceKm, tss, basis?.label)
    }

    /// Scores each leg of a multisport session in place and returns the row
    /// totals. Every leg is a normal single-sport details dict, so each goes
    /// through `score` unchanged — the bike leg gets power TSS, the run leg
    /// rTSS. Row TSS is their sum (nil when no leg scored, e.g. a session that
    /// is only transitions); the basis lists the distinct per-leg bases in
    /// order, so a partly HR-derived total isn't over-trusted.
    static func scoreSegments(_ segments: inout [WorkoutSegment], snapshot: PerformanceSnapshot,
                              zoneSamples: [String: ZoneSamples])
        -> (distanceKm: Double, tss: Double?, basis: String?) {
        var distanceKm = 0.0, total = 0.0, scored = false
        var bases: [String] = []
        for i in segments.indices {
            let legSamples = segments[i].sourceId.flatMap { zoneSamples[$0] } ?? [:]
            let (km, tss, basis) = score(&segments[i].details, snapshot: snapshot, zoneSamples: legSamples)
            segments[i].tss = tss
            segments[i].tssBasis = basis
            distanceKm += km
            if let tss { total += tss; scored = true }
            if let basis, !bases.contains(basis) { bases.append(basis) }
        }
        guard scored else { return (round2(distanceKm), nil, nil) }
        return (round2(distanceKm), round1(total), "segments: " + bases.joined(separator: " + "))
    }

    /// Re-bucketing input for one multisport row: each leg's stored histogram, keyed
    /// the way `scoreSegments` looks legs up.
    static func legZoneSamples(_ segments: [WorkoutSegment]) -> [String: ZoneSamples] {
        Dictionary(segments.compactMap { s in
            s.sourceId.flatMap { id in ZoneHistogram.decode(s.zoneHistogramData).map { (id, $0) } }
        }, uniquingKeysWith: { a, _ in a })
    }

    /// What a stored workout scores against `snapshot` instead of the thresholds of its own
    /// day; the stored score stays. Nil where any part of the number would still be the old
    /// one: a TSS the athlete entered, or a score that doesn't read `snapshot`.
    static func rescored(_ workout: SeasonWorkout, snapshot: PerformanceSnapshot) -> Double? {
        guard !workout.hasEnteredTSS else { return nil }
        // Without a histogram the heart-rate score reads seconds bucketed against the old
        // threshold; a swim without CSS or distance gets the typical intensity whatever the
        // thresholds are.
        func isCurrent(_ basis: String?, distanceKm: Double) -> Bool {
            switch basis {
            case TSSCalculator.Basis.hrZones.label: false
            case TSSCalculator.Basis.swimDuration.label: snapshot.cssPaceSeconds != nil && distanceKm > 0
            default: true
            }
        }
        guard workout.segmentsJSON.isEmpty else {
            var segments = WorkoutSegments.decode(workout.segmentsJSON)
            let scoredBefore = segments.map { $0.tss != nil }
            let tss = scoreSegments(&segments, snapshot: snapshot, zoneSamples: legZoneSamples(segments)).tss
            let isWhole = zip(segments, scoredBefore).allSatisfy { leg, before in
                leg.tss == nil ? !before
                    : isCurrent(leg.tssBasis, distanceKm: leg.distanceKm)
            }
            return isWhole ? tss : nil
        }
        guard var details = workout.detailsJSON.jsonObject else { return nil }
        let (km, tss, basis) = score(&details, snapshot: snapshot,
                                     zoneSamples: ZoneHistogram.decode(workout.zoneHistogramData) ?? [:])
        return isCurrent(basis, distanceKm: km) ? tss : nil
    }

    /// Splits the TSS the athlete entered for a multisport session over its legs, so the
    /// per-sport sums match the total: by the legs' own scores, or by duration when none
    /// has one.
    static func distribute(_ total: Double, over segments: inout [WorkoutSegment]) {
        let scores = segments.map { $0.tss ?? 0 }
        let weights = scores.contains { $0 > 0 } ? scores : segments.map { $0.isTransition ? 0 : $0.durationMinutes }
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return }
        for i in segments.indices where weights[i] > 0 {
            segments[i].tss = total * weights[i] / sum
            segments[i].tssBasis = TSSCalculator.Basis.entered.label
        }
    }
}
