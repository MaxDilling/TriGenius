import Foundation

// MARK: - Ingest DTO

/// Sendable snapshot used to hand activities from the (non-MainActor) data
/// sources to the MainActor-bound store.
struct IngestedActivity: Sendable {
    let id: String
    let source: String
    let date: Date
    let sport: String
    let name: String
    let durationMinutes: Double
    /// Source-declared distance (km); a fallback only — the store re-derives the
    /// effective distance (swim cleaning / manual override) when it scores.
    let distanceKm: Double
    /// Normalized, *unscored* activity JSON. The store computes TSS + the resolved
    /// distance from this at ingest (see `TrainingDataStore.ingest`).
    let detailsJSON: String
    /// Encoded max-mean power curve (`PowerCurve.encode`), "" when the source has
    /// no power stream for this activity.
    let powerCurveJSON: String
    /// Encoded fastest times per distance (`PaceCurve.encode`), "" for anything but a run.
    let paceCurveJSON: String
    /// 1 Hz metric streams (`WorkoutStreams.encode`), empty when the source
    /// delivered none.
    let streamsData: Data
    /// Multisport legs (`WorkoutSegments.encode`), "" for a single-sport activity.
    /// Also *unscored* — the store scores each leg and sums at ingest.
    let segmentsJSON: String
    /// Full-resolution stream input for time-in-zone. Transient: bucketed into the
    /// details at ingest (`ZoneBucketing`) against the thresholds of the activity's
    /// own date, then dropped — only the bucketed seconds are stored. Split the same
    /// way the details are, so each scored unit gets its own streams: this activity's
    /// own, and one entry per multisport leg keyed by that leg's `sourceId`.
    let zoneSamples: ZoneSamples
    let legZoneSamples: [String: ZoneSamples]
    /// See `WorkoutRecord.ingestVersion`.
    var ingestVersion = 0
}

/// Sendable snapshot used to hand planned workouts from the (non-MainActor)
/// data sources / coach tools to the MainActor-bound store. `date` is normalized
/// to start-of-day on ingest.
struct IngestedScheduledWorkout: Sendable {
    let id: String
    let source: String
    let date: Date
    let sport: String
    let name: String
    let targetDurationMinutes: Double
    /// Planned total distance in meters for a distance-goal workout, 0 if time-based.
    var targetDistanceMeters: Double = 0
    let targetTSS: Double?
    let notes: String
    /// Compact structured steps, JSON-encoded (see `WorkoutRecord.stepsJSON`).
    var stepsJSON: String = "[]"
    /// Pool length in meters for swim workouts, when the source specifies one.
    var poolLengthMeters: Double? = nil
    /// The completed activity a source (e.g. Garmin) linked to this plan.
    var associatedActivityId: String? = nil
    /// Per-target external ids, JSON-encoded. Preserved across resyncs.
    var externalRefsJSON: String = "{}"
    var isAdaptiveSuggestion = false
    /// Set on a new row only; an existing one keeps its own.
    var deload = Deload.State.season
}

/// One day's summed load — the unit the PMC engine works on.
struct DailyLoad: Sendable, Identifiable {
    let date: Date
    let load: TrainingLoad
    var id: Date { date }
}

/// Sendable performance value handed from the (non-MainActor) data sources to
/// the MainActor-bound store. `date` is normalized to start-of-day on ingest.
struct IngestedMetric: Sendable {
    let metricKey: String
    let value: Double
    let unit: String
    let source: String
    let date: Date
}
