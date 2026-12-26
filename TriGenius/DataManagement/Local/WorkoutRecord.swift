import Foundation
import SwiftData

// MARK: - SwiftData model
//
// CloudKit-readiness (NSPersistentCloudKitContainer): every `@Model` here keeps
// `id` (and the other natural keys) as a *plain* attribute — no
// `@Attribute(.unique)`, which CloudKit can't enforce — and gives every stored
// attribute a default. Single-device dedup is handled by the fetch-by-id upsert
// in every ingest path; `TrainingDataStore.deduplicate()` is the safety net for
// the duplicates a CloudKit merge of two offline devices can create.

/// One workout slot — planned, completed, or both. Keyed by a stable id
/// (`garmin:<id>`, `healthkit:<uuid>`, `local:<uuid>`, a recurring session's
/// `Recurrence.planId`) so repeated syncs upsert instead of duplicating. Completed fields are non-optional with defaults so the
/// analytics layer (which only ever sees completed rows) reads them directly.
@Model
final class WorkoutRecord {
    var id: String = ""
    /// Origin of the record ("garmin", "healthkit", "local").
    var source: String = ""
    /// A provider's adaptive suggestion (Garmin Coach): the provider re-plans it daily
    /// around the athlete's own workouts, so it is never a fixed commitment.
    var isAdaptiveSuggestion: Bool = false
    /// Plan CRUD refuses the row: a race follows its ATP event, an adaptive
    /// suggestion is the provider's to change.
    var isReadOnly: Bool { source == TrainingDataStore.raceSource || isAdaptiveSuggestion }
    /// Whether the plan was made at a provider and is still the provider's.
    var isProvidersPlan: Bool { isPlanned && source != "local" && source != TrainingDataStore.raceSource }
    /// Whether the plan can become the first day of a series. A provider's is taken over
    /// for that (`TrainingDataStore.takeOver`).
    var canRepeat: Bool { !isReadOnly && !(isProvidersPlan && isCompleted) }
    /// Start-of-day date the workout belongs to (local), used for daily buckets.
    /// The *effective* date every reader consumes: the planned day while the row is
    /// an open plan, the actual start day once completed — a plan done a day early
    /// or late shows (and load-counts) on the day it was actually done. The planned
    /// slot survives separately in `plannedDate`.
    var date: Date = Date.distantPast
    /// Sport key (e.g. "running", "lap_swimming", "Cycling").
    var sport: String = ""
    var name: String = ""
    /// Per-write-target external ids, JSON-encoded: `{"garmin":"123","appleWatch":"<uuid>"}`.
    /// Lets a write-target switch re-push a plan that the new target hasn't seen,
    /// without losing the original.
    var externalRefsJSON: String = "{}"
    /// Local clock start time as minutes after midnight (e.g. 630 = 10:30). Same
    /// effective semantics as `date`: the planned time-of-day while open (set from
    /// the source's `"time"` field once completed). Nil → no specific time-of-day
    /// (kept in the all-day band).
    var startMinute: Int?
    /// Athlete edits layered over the source data, JSON-encoded (e.g.
    /// `manual_distance_m`, `manual_tss`, `feel`, `rpe`, `notes`). The durable authority for
    /// manual corrections: re-applied onto the completed section after every
    /// source write (`applyOverrides`), so a resync can rewrite `detailsJSON`
    /// blindly without losing them. "{}" when the athlete changed nothing.
    var overridesJSON: String = "{}"

    // MARK: Planned section (present when `isPlanned`)

    /// The day the workout was planned for — owned by the plan, never touched by a
    /// completion. Backs `unfold` (reopening a plan returns it to its slot) and
    /// keeps calendar sync from dragging a folded row back to the planned day.
    var plannedDate: Date?
    /// Planned time-of-day (minutes after midnight), same lifecycle as `plannedDate`.
    var plannedStartMinute: Int?
    /// Whether this row carries a plan (targets / structured steps).
    var isPlanned: Bool = false
    /// Planned duration in minutes (0 when unspecified).
    var targetDurationMinutes: Double = 0
    /// Planned total distance in meters for a distance-goal workout (e.g. a 5000 m
    /// swim), 0 when the plan is purely time-based. Kept alongside the duration so a
    /// distance goal survives re-materialization through `WorkoutPayloadBuilder`
    /// (without it, a re-pushed distance workout collapses to a duration heuristic).
    var targetDistanceMeters: Double = 0
    /// Planned TSS, when known. Nil → estimated from duration at read time.
    var targetTSS: Double?
    /// The workout's structured steps (warmup / repeat blocks / intervals /
    /// cooldown with power/pace/HR targets), JSON-encoded in the compact shape
    /// `PlannedWorkoutStructure` and `PlannedTSS` consume. "[]" when there's no
    /// structure (Garmin-Coach workouts, simple plans).
    var stepsJSON: String = "[]"
    /// Optional free-text description of the planned session.
    var notes: String = ""
    /// Pool length in meters for swim plans, when specified. Nil otherwise.
    var poolLengthMeters: Double?
    /// The library template the plan was made from; its later edits reach the
    /// plan until it is frozen (`PlanResolution`).
    var templateId: String?
    /// Whether the session is lightened (`Deload.State`). Goes with this row's steps:
    /// a merge takes both from the winner, never one of them.
    var deloadState: String = ""

    // MARK: Completed section (present when `isCompleted`)

    /// Whether this row carries a finished activity.
    var isCompleted: Bool = false
    var durationMinutes: Double = 0
    var distanceKm: Double = 0
    /// TSS — the Training Stress Score driving the PMC. Computed by the store at
    /// ingest against the thresholds current on the workout's own date. Nil when
    /// not yet completed / not scorable.
    var tss: Double?
    /// How `tss` was derived (e.g. "normalized power vs FTP", "heart-rate zone
    /// load") — surfaced so a fallback-derived score isn't over-trusted. Nil when
    /// not scored. Set alongside `tss` at ingest.
    var tssBasis: String?
    /// The full activity record, JSON-encoded — the rich blob the detail UI reads
    /// and the coach's lean `get_workouts` projection is derived from. "" when this
    /// row has no completed activity yet.
    var detailsJSON: String = ""
    /// Max-mean power per grid duration, computed at ingest from the source's raw
    /// power stream (`PowerCurve.encode`). "" when the activity has no power stream.
    var powerCurveJSON: String = ""
    /// A run's fastest time per distance, computed at ingest from the source's recorded
    /// distance (`PaceCurve.encode`), or why it has none; the fastest over the run legs
    /// of a multisport session. "" for anything that isn't a run, and for a run stored
    /// before the times were.
    var paceCurveJSON: String = ""
    /// Best *steady* 20-minute mean HR in this activity (`LTHREstimate.steadyWindow`),
    /// 0 when none qualified. Stored raw and unfiltered: rejection against HRmax
    /// happens at read time, so correcting a wrong HRmax re-filters the whole history
    /// without re-ingesting it.
    var steadyHR20: Double = 0
    /// This activity's peak HR, the input to that rejection.
    var peakHR: Double = 0
    /// Best mean power per duration paired with the heart rate held across those same
    /// seconds (`VO2maxEstimate.profile`), "" for anything without both streams. Stored
    /// raw for the same reason as `steadyHR20`: the reconstruction needs HRmax, HRrest
    /// and mass, so keeping the pair lets a corrected input re-resolve history.
    var submaxProfileJSON: String = ""
    /// The W′ floor this ride proves at each CP of `CriticalPowerEstimate`'s grid, kJ
    /// (`CriticalPowerEstimate.floors`), "" for anything but a single-sport ride with
    /// power. Stored per CP rather than at one CP, because the CP it is read against is
    /// a read-time estimate.
    var wPrimeFloorsJSON: String = ""
    /// Heart rate → best grade-adjusted speed for this run (`LTPaceEstimate.profile`),
    /// "" for anything that isn't a run with both streams. Stored instead of a finished
    /// MAS for the same reason as `steadyHR20`: the reconstruction needs HRmax and
    /// HRrest, and keeping the raw profile lets a corrected HRmax re-resolve history.
    var paceHRProfileJSON: String = ""
    /// 1 Hz metric streams incl. the GPS track (`WorkoutStreams.encode`), the detail charts'
    /// data. Empty when the source delivered no streams for this activity.
    var streamsData: Data = Data()
    /// Value→seconds zone distribution (`ZoneHistogram`), kept so a threshold change
    /// re-buckets time-in-zone exactly without re-fetching the raw stream. Empty for
    /// a multisport row — its legs carry their own.
    var zoneHistogramData: Data = Data()
    /// The legs of a multisport session (`WorkoutSegments.encode`), "" for a
    /// single-sport row. When present, `tss` and `distanceKm` are the sum over
    /// these and every per-sport reader goes through `sportContributions`.
    var segmentsJSON: String = ""
    /// The source extractor version that wrote the completed section
    /// (`GarminService.ingestVersion`); a sync re-fetches every row below the
    /// current one. 0 for sources that don't version their extraction.
    var ingestVersion: Int = 0

    init(
        id: String,
        source: String,
        date: Date,
        sport: String,
        name: String,
        externalRefsJSON: String = "{}",
        startMinute: Int? = nil,
        isPlanned: Bool = false,
        targetDurationMinutes: Double = 0,
        targetDistanceMeters: Double = 0,
        targetTSS: Double? = nil,
        stepsJSON: String = "[]",
        notes: String = "",
        poolLengthMeters: Double? = nil,
        isCompleted: Bool = false,
        durationMinutes: Double = 0,
        distanceKm: Double = 0,
        tss: Double? = nil,
        tssBasis: String? = nil,
        detailsJSON: String = "",
        powerCurveJSON: String = "",
        paceCurveJSON: String = "",
        steadyHR20: Double = 0,
        peakHR: Double = 0,
        paceHRProfileJSON: String = "",
        submaxProfileJSON: String = "",
        wPrimeFloorsJSON: String = "",
        streamsData: Data = Data(),
        zoneHistogramData: Data = Data(),
        segmentsJSON: String = ""
    ) {
        self.id = id
        self.source = source
        self.date = date
        self.sport = sport
        self.name = name
        self.externalRefsJSON = externalRefsJSON
        self.startMinute = startMinute
        self.isPlanned = isPlanned
        self.targetDurationMinutes = targetDurationMinutes
        self.targetDistanceMeters = targetDistanceMeters
        self.targetTSS = targetTSS
        self.stepsJSON = stepsJSON
        self.notes = notes
        self.poolLengthMeters = poolLengthMeters
        self.isCompleted = isCompleted
        self.durationMinutes = durationMinutes
        self.distanceKm = distanceKm
        self.tss = tss
        self.tssBasis = tssBasis
        self.detailsJSON = detailsJSON
        self.powerCurveJSON = powerCurveJSON
        self.paceCurveJSON = paceCurveJSON
        self.steadyHR20 = steadyHR20
        self.peakHR = peakHR
        self.paceHRProfileJSON = paceHRProfileJSON
        self.submaxProfileJSON = submaxProfileJSON
        self.wPrimeFloorsJSON = wPrimeFloorsJSON
        self.streamsData = streamsData
        self.zoneHistogramData = zoneHistogramData
        self.segmentsJSON = segmentsJSON
    }
}

extension WorkoutRecord {
    /// Per-target external ids decoded from `externalRefsJSON`.
    var externalRefs: [String: String] {
        guard let d = externalRefsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: String] else { return [:] }
        return obj
    }

    /// `detailsJSON` parsed — on every access, so a reader that needs it twice keeps it.
    var details: [String: Any] { detailsJSON.jsonObject ?? [:] }

    /// The HR readings this row was scored from — the stored histogram, the same
    /// input `rescoreAllActivities` replays. Empty for a row written before histograms.
    var storedHeartRateSamples: [NormalizedStream.Sample] {
        (ZoneHistogram.decode(zoneHistogramData) ?? [:])[.heartRate] ?? []
    }

    /// The stored id of this row's completed activity — the row's own id, or the
    /// fold link when the actuals live on a plan row.
    var completedActivityId: String {
        externalRefs[TrainingDataStore.completedRefKey] ?? id
    }

    /// Parse `"HH:mm"` (the value `GarminService` writes from `startTimeLocal`) into
    /// minutes after midnight. Used at completed-ingest to populate `startMinute`.
    static func clockMinute(fromDetails detailsJSON: String) -> Int? {
        (detailsJSON.jsonObject?["time"] as? String).flatMap { clockMinute($0) }
    }

    /// Minutes after midnight of `"HH:mm"`.
    static func clockMinute(_ time: String) -> Int? {
        let parts = time.split(separator: ":")
        guard parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }
}

// MARK: - External-ref mutation (model-side helper)

extension WorkoutRecord {
    /// Set or clear one target's external id in `externalRefsJSON`.
    func setExternalRef(target: String, externalId: String?) {
        var refs = externalRefs
        if let externalId { refs[target] = externalId } else { refs.removeValue(forKey: target) }
        externalRefsJSON = (try? JSONSerialization.data(withJSONObject: refs))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
