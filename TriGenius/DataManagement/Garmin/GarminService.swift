import Foundation
import os

// MARK: - Garmin Service
//
// High-level orchestration ported from TriGenius_python/garmin/service.py.
// Each public method returns a ToolResult-style JSON string for the coach,
// except `syncUserSettings` which also returns the parsed settings dict so the
// caller can persist them into CoachMemory (as the Python CLI does).
//
// A `nonisolated` Sendable class, not an actor: it holds no mutable state (only
// the immutable `client`/`log`), so there is no boundary between it and
// `GarminClient` — the raw JSON they exchange stays in one isolation domain.
// Only values handed back to a MainActor caller cross a boundary (hence the
// `sending` results on the two methods that return a `[String: Any]`).

nonisolated final class GarminService: Sendable {

    static let shared = GarminService()
    private let client = GarminClient.shared
    private let log = Logger(subsystem: "net.Narica.TriGenius", category: "Garmin")
    private init() {}

    // MARK: - Debug

    /// Provenance of a run's normalized pace, recomputed live for the debug export —
    /// the `directSpeed` stream (each sample covering the gap to the next) through the shared
    /// `NormalizedStream`, plus the raw samples. Mirrors HealthKit's diagnostics so the
    /// export shape is identical across sources. Nil when details can't be fetched.
    func speedStreamDiagnostics(activityId: String) async -> sending [String: Any]? {
        guard let details = try? await client.getActivityDetails(id: activityId) else { return nil }
        let samples = GarminTransform.metricSegments(details, key: "directSpeed")
            .flatMap { $0 }.filter { $0 >= 0 }
            .map { (value: $0, seconds: 1.0) }
        var d = NormalizedStream.diagnostics(samples)
        d["source"] = "directSpeed"
        if let m = d["mean_value"] as? Double, m > 0 { d["mean_pace_s_per_km"] = round1(1000.0 / m) }
        if let n = d["normalized_value"] as? Double, n > 0 { d["normalized_pace_s_per_km"] = round1(1000.0 / n) }
        return d
    }

    // MARK: - Result helpers

    /// JSON-safe value: the wrapped value, or NSNull when nil.
    private func orNull(_ v: Any?) -> Any { if let v { return v }; return NSNull() }

    /// `{z1…z5: [lo, hi]}` from six ascending bounds (z1 floor … top cap).
    private func zoneBands(_ bounds: [Int]) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for i in 0..<5 { out["z\(i + 1)"] = [bounds[i], bounds[i + 1]] }
        return out
    }

    private func resultString(success: Bool, data: Any?, message: String) -> String {
        if !success { return "✗ Error: \(message)" }
        let json = data.map { String(compactJSON: $0) } ?? ""
        return "✓ \(message)\n\(json)"
    }

    private func authMessage(_ error: Error) -> String {
        if let g = error as? GarminAuthError { return g.errorDescription ?? "\(error)" }
        return "\(error)"
    }

    // MARK: - Activity formatting

    private func activityTypeToSport(_ id: Int?) -> String? {
        guard let id else { return nil }
        return GarminMappings.activityTypeToSport[id] ?? "other"
    }

    /// Full activity details with the truncation retry: Garmin caps the response at
    /// `maxChart` rows, so when `metricsCount < totalMetricsCount` re-fetch sized to
    /// the total — without it long rides get a silently clipped stream.
    private func fetchFullDetails(id: String) async throws -> [String: Any] {
        var detail = try await client.getActivityDetails(id: id, maxChart: 20000, maxPoly: 0)
        let total = (detail["totalMetricsCount"] as? NSNumber)?.intValue ?? 0
        let metricsCount = (detail["metricsCount"] as? NSNumber)?.intValue ?? 0
        if total > 0, metricsCount > 0, metricsCount < total {
            detail = try await client.getActivityDetails(id: id, maxChart: total, maxPoly: 0)
        }
        return detail
    }

    /// `fetch`'s result, or nil when Garmin holds none for the activity (HTTP 404).
    /// Any other failure throws: an activity is stored only once every fetch went
    /// through, so a dropped connection leaves it missing for the next sync to retry
    /// rather than stored without the data that fetch carried.
    private func ifPresent<T>(_ fetch: () async throws -> T) async throws -> T? {
        do { return try await fetch() } catch GarminAuthError.http(status: 404, detail: _) { return nil }
    }

    /// The legs of a multisport parent, shaped into segments. Garmin files each leg
    /// (and each transition) as its own activity, reachable only via the parent's
    /// `metadataDTO.childIds` — the activity list returns the parent alone. Each
    /// child runs through `formatActivityRecord` unchanged, so a leg produces the
    /// same record it would as a standalone activity, keeps its own streams and
    /// scores the same TSS. Returns the segments plus the bike leg's power curve
    /// (the only leg whose power belongs under the cycling key), the run legs' pace
    /// curve and each leg's zone streams, keyed by its `sourceId`. Empty when not a
    /// multisport parent.
    private func multisportSegments(_ activity: [String: Any], dto: [String: Any]?) async throws
        -> (segmentsJSON: String, powerCurveJSON: String, paceCurveJSON: String, legZoneSamples: [String: ZoneSamples]) {
        // The list entry only *flags* a multisport parent (`parent: true`); the
        // child ids live in the activity's own DTO.
        guard activity["parent"] as? Bool == true, let dto,
              let metadata = dto["metadataDTO"] as? [String: Any],
              let childIds = metadata["childIds"] as? [Any], !childIds.isEmpty,
              let parentStart = GarminTransform.timestamp((dto["summaryDTO"] as? [String: Any])?["startTimeGMT"])
        else { return ("", "", "", [:]) }

        var segments: [WorkoutSegment] = []
        var powerCurveJSON = ""
        var paceCurves: [PaceCurve.Efforts] = []
        var legZoneSamples: [String: ZoneSamples] = [:]
        for child in childIds {
            guard let dto = try await ifPresent({ try await client.getActivity(id: "\(child)") }) else { continue }
            let leg = try await formatActivityRecord(GarminTransform.flattenActivity(dto), dto: dto)
            if leg.record["cycling"] != nil, !leg.powerCurveJSON.isEmpty { powerCurveJSON = leg.powerCurveJSON }
            if let pace = PaceCurve.decode(leg.paceCurveJSON) { paceCurves.append(pace) }
            let start = GarminTransform.timestamp((dto["summaryDTO"] as? [String: Any])?["startTimeGMT"]) ?? parentStart
            let sourceId = "garmin:\(child)"
            legZoneSamples[sourceId] = leg.zoneSamples
            segments.append(WorkoutSegment(
                offsetSeconds: start.timeIntervalSince(parentStart),
                sourceId: sourceId, details: leg.record, streamsData: leg.streamsData))
        }
        return (WorkoutSegments.encode(segments.sorted { $0.offsetSeconds < $1.offsetSeconds }),
                powerCurveJSON, PaceCurve.encode(legs: paceCurves), legZoneSamples)
    }

    /// One activity shaped into the ingest schema: the normalized record plus the
    /// derived blobs the store needs. A multisport parent carries its legs in
    /// `segmentsJSON` and their zone streams in `legZoneSamples`.
    private struct FormattedActivity {
        var record: [String: Any] = [:]
        var powerCurveJSON = ""
        var paceCurveJSON = ""
        var streamsData = Data()
        var segmentsJSON = ""
        var zoneSamples: ZoneSamples = [:]
        var legZoneSamples: [String: ZoneSamples] = [:]
    }

    /// `dto` is the activity's own DTO when the caller already holds it (a multisport
    /// leg); otherwise it is fetched here — the list entry lacks the athlete's
    /// rating and a parent's child ids.
    private func formatActivityRecord(_ activity: [String: Any], dto: [String: Any]? = nil) async throws -> FormattedActivity {
        let startTime = activity["startTimeLocal"] as? String ?? ""
        let activityType = (activity["activityType"] as? [String: Any])?["typeKey"] as? String ?? "unknown"
        let activityId = activity["activityId"].map { "\($0)" }

        // A multisport parent carries no per-discipline data of its own — its legs
        // do, as segments. The bike leg's power curve and the run legs' pace curve
        // become the row's.
        var dto = dto
        if dto == nil, let activityId { dto = try await ifPresent { try await client.getActivity(id: activityId) } }
        let (segmentsJSON, legPowerCurve, legPaceCurve, legZoneSamples) = try await multisportSegments(activity, dto: dto)
        var powerCurveJSON = legPowerCurve
        var paceCurveJSON = legPaceCurve

        // One full-details fetch feeds NGP, the power and pace curve and the metric
        // streams (callers gate this function to new/forced activities only). A parent
        // needs none of them — each leg fetched its own — so it skips the fetch.
        var details: [String: Any]?
        if let activityId, segmentsJSON.isEmpty { details = try await ifPresent { try await fetchFullDetails(id: activityId) } }

        func intOrNull(_ key: String) -> Any { Coerce.double(activity[key]).map { Int($0.rounded()) } ?? NSNull() }

        var data: [String: Any] = [
            "id": activity["activityId"] ?? NSNull(),
            "name": activity["activityName"] as? String ?? "Activity",
            "date": startTime.count >= 10 ? String(startTime.prefix(10)) : "",
            "time": startTime.count > 11 ? String(startTime.dropFirst(11).prefix(5)) : "",
            "end_time": Coerce.double(activity["elapsedDuration"])
                .flatMap { GarminTransform.endClock(startTimeLocal: startTime, elapsedSeconds: $0) } ?? NSNull(),
            "sport": activityType,
            "duration_minutes": round1((Coerce.double(activity["duration"]) ?? 0) / 60),
            "distance_km": round2((Coerce.double(activity["distance"]) ?? 0) / 1000),
            "calories": activity["calories"] ?? NSNull(),
            "location": activity["locationName"] ?? NSNull(),
            "avg_hr": intOrNull("averageHR"),
            "max_hr": intOrNull("maxHR"),
            "elevation_gain_m": intOrNull("elevationGain"),
            "elevation_loss_m": intOrNull("elevationLoss")
        ]

        // Athlete's subjective post-workout feedback, mirroring Garmin's "How did
        // you feel?" / perceived-effort prompt — only in the activity's own DTO,
        // never in the list entry. Garmin stores feel as 0/25/50/75/100 → mapped to
        // a 1–5 scale, and RPE as 0–100 (×10) → a 1–10 scale.
        let summary = dto?["summaryDTO"] as? [String: Any]
        if let feel = Self.mappedFeel(summary?["directWorkoutFeel"]) { data["feel"] = feel }
        if let rpe = Self.mappedRpe(summary?["directWorkoutRpe"]) { data["rpe"] = rpe }
        if let desc = (dto?["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            data["notes"] = desc
        }

        // Branch on the sport *family* so every source spelling (road_biking,
        // gravel_cycling, trail_running, …) gets its per-sport section.
        let family = SportFamily(sportKey: activityType)
        if family == .run {
            var running: [String: Any] = [
                "avg_pace_min_km": orNull(GarminTransform.speedToPace(Coerce.double(activity["averageSpeed"]), distanceM: 1000)),
                "best_pace_min_km": orNull(GarminTransform.speedToPace(Coerce.double(activity["maxSpeed"]), distanceM: 1000)),
                "avg_cadence_spm": orNull(Coerce.double(activity["averageRunningCadenceInStepsPerMinute"]).map { Int($0.rounded()) }),
                "max_cadence_spm": orNull(Coerce.double(activity["maxRunningCadenceInStepsPerMinute"]).map { Int($0.rounded()) }),
                "avg_power_w": orNull(Coerce.double(activity["avgPower"]).map { Int($0.rounded()) }),
                "avg_vertical_oscillation_cm": orNull(Coerce.double(activity["avgVerticalOscillation"]).map { round1($0) }),
                "avg_ground_contact_time_ms": orNull(Coerce.double(activity["avgGroundContactTime"]).map { Int($0.rounded()) }),
                "avg_stride_length_cm": orNull(Coerce.double(activity["avgStrideLength"]).map { Int($0.rounded()) }),
                "steps": orNull(activity["steps"])
            ]
            // Normalized pace (sec/km) for rTSS — NGS from the 1 Hz speed stream only.
            // Left null when the stream is unavailable; never substituted with the
            // average pace (a different number, not a normalized one). Grade ignored
            // (future NGP). Only runs for NEW activities (callers gate on the cache).
            var normPaceSecPerKm: Double?
            if let details, let ngs = GarminTransform.normalizedSpeedMps(details), ngs > 0 {
                normPaceSecPerKm = 1000.0 / ngs
            }
            running["normalized_pace_s_per_km"] = normPaceSecPerKm.map { round1($0) } ?? NSNull()
            data["running"] = running
            paceCurveJSON = PaceCurve.encode(GarminTransform.paceEfforts(details ?? [:]))
        } else if family == .bike {
            let avgSpeed = Coerce.double(activity["averageSpeed"]) ?? 0
            let cycling: [String: Any] = [
                "avg_speed_kmh": avgSpeed > 0 ? round1(avgSpeed * 3.6) : NSNull(),
                "max_speed_kmh": Coerce.double(activity["maxSpeed"]).map { round1($0 * 3.6) } ?? NSNull(),
                "avg_power_w": Coerce.double(activity["avgPower"]).map { Int($0.rounded()) } ?? NSNull(),
                "max_power_w": Coerce.double(activity["maxPower"]).map { Int($0.rounded()) } ?? NSNull(),
                "normalized_power_w": Coerce.double(activity["normPower"]).map { Int($0.rounded()) } ?? NSNull(),
                "avg_cadence_rpm": Coerce.double(activity["averageBikingCadenceInRevPerMinute"]).map { Int($0.rounded()) } ?? NSNull()
            ]
            data["cycling"] = cycling
            // Max-mean power curve from the 1 Hz `directPower` stream. No stream → "".
            if let details {
                powerCurveJSON = PowerCurve.encode(PowerCurve.maxMeans(
                    segments: GarminTransform.metricSegments(details, key: "directPower")))
            }
        } else if family == .swim {
            let poolLengthM = Coerce.double(activity["poolLength"]).map { $0 / 100 }
            var intervals: [[String: Any]]? = nil
            var lengths: [[String: Any]] = []
            if let activityId {
                if let splits = try await ifPresent({ try await client.getActivitySplits(id: activityId) }),
                   let lapDTOs = splits["lapDTOs"] as? [[String: Any]], !lapDTOs.isEmpty {
                    let built = GarminTransform.buildSwimIntervals(lapDTOs, poolLengthM: poolLengthM)
                    intervals = built.isEmpty ? nil : built
                    // Store the per-length data so SwimLengthCleaner can rejoin Garmin's
                    // over-counted lengths — at ingest (via TSSScoring) and on recompute.
                    lengths = GarminTransform.activeSwimLengths(lapDTOs).map {
                        ["d": round1($0.durationSeconds), "s": $0.strokes, "m": $0.distanceMeters]
                    }
                }
            }
            let avgPace100 = GarminTransform.speedToPace(Coerce.double(activity["averageSpeed"]), distanceM: 100)
            let garminDistanceM = Coerce.double(activity["distance"]).map { round1($0) }
            var swimming: [String: Any] = [
                "pool_length_m": poolLengthM ?? NSNull(),
                "avg_swolf": activity["averageSwolf"] ?? NSNull(),
                "avg_strokes_per_length": activity["avgStrokes"] ?? NSNull(),
                "total_lengths": activity["activeLengths"] ?? NSNull(),
                "intervals": intervals ?? NSNull()
            ]
            swimming["avg_pace_per_100m"] = avgPace100 ?? NSNull()
            swimming["garmin_distance_m"] = garminDistanceM ?? NSNull()
            swimming["lengths"] = lengths.isEmpty ? NSNull() : lengths
            data["swimming"] = swimming
            // Effective distance + sTSS are resolved by the store at ingest
            // (`TrainingDataStore.ingest` → `TSSScoring.score`).
        } else if family == .strength, let activityId,
                  let sets = try await ifPresent({ try await client.getActivityExerciseSets(id: activityId) }),
                  let exercises = GarminTransform.strengthExercises(sets), !exercises.isEmpty {
            data["strength"] = ["exercises": exercises]
        }

        // Downsampled metric streams for the detail charts. Cadence key is per
        // sport; a key the details don't carry is simply an absent metric.
        // NOTE: `directHeartRate`/`directBikeCadence`/`directDoubleCadence` are the
        // documented detail keys — validate against a real capture (`ref/garmin_api/`).
        var streamsData = Data()
        var zoneSamples: ZoneSamples = [:]
        if let details {
            var keys: [WorkoutStreams.Metric: String] = [
                .heartRate: "directHeartRate", .power: "directPower",
                .speed: "directSpeed", .elevation: "directElevation",
                .latitude: "directLatitude", .longitude: "directLongitude"
            ]
            if data["running"] != nil {
                keys[.cadence] = "directDoubleCadence"
                keys[.distance] = "sumDistance"
                keys[.verticalOscillation] = "directVerticalOscillation"
                keys[.groundContactTime] = "directGroundContactTime"
                keys[.strideLength] = "directStrideLength"
            }
            if data["cycling"] != nil { keys[.cadence] = "directBikeCadence" }
            var metrics: [WorkoutStreams.Metric: [(offset: Double, value: Double)]] = [:]
            for (metric, key) in keys {
                let samples = GarminTransform.metricSamples(details, key: key)
                if !samples.isEmpty { metrics[metric] = samples }
            }
            if metrics[.heartRate] == nil {
                let hr = GarminTransform.heartRateSamples(details)
                if !hr.isEmpty { metrics[.heartRate] = hr }
            }
            streamsData = WorkoutStreams.encode(
                spanSeconds: Coerce.double(activity["duration"]) ?? 0, metrics: metrics)

            // Zone input: the same 1 Hz streams, bucketed at ingest against the
            // athlete's own thresholds. Pace runs on the grade-adjusted speed, so a
            // hilly run's zones and its rTSS rest on the same numbers — the raw
            // `directSpeed` above stays the chart's measurement.
            if let hr = metrics[.heartRate] { zoneSamples[.heartRate] = ZoneBucketing.durationSamples(hr) }
            if let power = metrics[.power] { zoneSamples[.power] = ZoneBucketing.durationSamples(power) }
            if data["running"] != nil {
                let graded = GarminTransform.gradeAdjustedSamples(details)
                if !graded.isEmpty { zoneSamples[.pace] = graded }
            }
        }
        return FormattedActivity(record: data, powerCurveJSON: powerCurveJSON, paceCurveJSON: paceCurveJSON,
                                 streamsData: streamsData,
                                 segmentsJSON: segmentsJSON, zoneSamples: zoneSamples,
                                 legZoneSamples: legZoneSamples)
    }

    /// Garmin feel buckets (0/25/50/75/100) → 1–5. Nil when not rated.
    private static func mappedFeel(_ raw: Any?) -> Int? {
        guard let v = Coerce.double(raw) else { return nil }
        return min(5, max(1, Int((v / 25).rounded()) + 1))
    }

    /// Garmin RPE (0–100, i.e. RPE ×10) → 1–10. Nil/0 means not rated.
    private static func mappedRpe(_ raw: Any?) -> Int? {
        guard let v = Coerce.double(raw), v > 0 else { return nil }
        return min(10, max(1, Int((v / 10).rounded())))
    }

    /// Build the local-DB ingest snapshot from a *formatted* coach record. Stores
    /// the full normalized record as `detailsJSON` (the rich blob the detail UI and
    /// the coach's lean `get_workouts` projection both read from); TSS + the
    /// effective distance are computed by the store at ingest
    /// (`TrainingDataStore.ingest`), scored against the activity's own date. Returns
    /// nil without an id/date.
    private func ingestDTO(_ formatted: FormattedActivity) -> IngestedActivity? {
        let rec = formatted.record
        guard let idNum = rec["id"] as? NSNumber else { return nil }
        guard let dateStr = rec["date"] as? String, let date = GarminTransform.date(from: dateStr) else { return nil }
        let detailsJSON = (try? JSONSerialization.data(withJSONObject: rec))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return IngestedActivity(
            id: "garmin:\(idNum.intValue)",
            source: "garmin",
            date: date,
            sport: rec["sport"] as? String ?? "unknown",
            name: rec["name"] as? String ?? "Activity",
            durationMinutes: (rec["duration_minutes"] as? NSNumber)?.doubleValue ?? 0,
            distanceKm: (rec["distance_km"] as? NSNumber)?.doubleValue ?? 0,
            detailsJSON: detailsJSON,
            powerCurveJSON: formatted.powerCurveJSON,
            paceCurveJSON: formatted.paceCurveJSON,
            streamsData: formatted.streamsData,
            segmentsJSON: formatted.segmentsJSON,
            zoneSamples: formatted.zoneSamples,
            legZoneSamples: formatted.legZoneSamples,
            ingestVersion: Self.ingestVersion
        )
    }

    // MARK: - Activity sync

    /// The shape `formatActivityRecord` fetches and extracts. Bump it with every
    /// change there that stored rows have to be re-fetched for — the next sync then
    /// refreshes each older row. A change derivable from the stored streams is a
    /// local recompute instead.
    static let ingestVersion = 2

    /// Activities per store write. The batches run oldest first, so each scores
    /// against the threshold evidence of every earlier activity, exactly as one
    /// write of the whole range would.
    private static let ingestBatch = 25

    /// Bring `[startDate, endDate]` (`yyyy-MM-dd`, inclusive) up to date: fetch every
    /// activity Garmin lists there that the store lacks or holds below
    /// `ingestVersion` — with `force`, every one — and ingest it. Returns how many
    /// were fetched, or nil when the listing or any activity failed: that activity
    /// stays missing or outdated, and the caller keeps its watermark so the next
    /// sync retries it.
    func syncActivities(startDate: String, endDate: String, force: Bool = false,
                        progress: SyncProgressHandler? = nil) async -> Int? {
        let erasures = await TrainingDataStore.shared.erasures
        guard let listed = try? await client.getActivitiesByDate(start: startDate, end: endDate) else { return nil }
        let ids = Set(listed.compactMap(Self.storedId))
        let needed = force ? ids : await TrainingDataStore.shared.idsNeedingFetch(
            ids, source: "garmin", version: Self.ingestVersion)
        let toFetch = listed.filter { Self.storedId($0).map(needed.contains) ?? false }
            .sorted { ($0["startTimeLocal"] as? String ?? "") < ($1["startTimeLocal"] as? String ?? "") }
        var batch: [IngestedActivity] = []
        var failed = 0
        for (i, activity) in toFetch.enumerated() {
            await progress?(i, toFetch.count)
            do {
                if let dto = ingestDTO(try await formatActivityRecord(activity)) { batch.append(dto) }
            } catch {
                failed += 1
                log.error("\(Self.storedId(activity) ?? "activity", privacy: .public) not stored: \(error.localizedDescription, privacy: .public)")
            }
            if batch.count == Self.ingestBatch {
                await TrainingDataStore.shared.ingest(batch, unlessErasedSince: erasures)
                batch = []
            }
        }
        await TrainingDataStore.shared.ingest(batch, unlessErasedSince: erasures)
        await progress?(toFetch.count, toFetch.count)
        return failed == 0 ? toFetch.count : nil
    }

    private static func storedId(_ activity: [String: Any]) -> String? {
        (activity["activityId"] as? NSNumber).map { "garmin:\($0.intValue)" }
    }

    // MARK: - fetchMetricHistory (wellness + performance range endpoints)
    //
    // One range call per metric type (no per-day looping) → a flat list of dated
    // samples for the local time-series DB (`MetricKeys.wellness` +
    // `MetricKeys.performance`). Best-effort: any endpoint that fails contributes
    // nothing. Parsing lives in `GarminTransform`; this maps each list onto a
    // metric key + unit. Speeds (CSS, LT) are stored raw in m/s — pace is a
    // display transform applied later (see `TrainingDataStore.latestSnapshot`).
    func fetchMetricHistory(startDate: String, endDate: String) async -> [IngestedMetric] {
        // Threshold endpoints share the daily/LATEST/running aggregation.
        let thresholdQuery = [("aggregation", "daily"), ("aggregationStrategy", "LATEST"), ("sport", "RUNNING")]

        // Independent range calls fire concurrently. `get` flattens the throwing
        // optional so a single failure just yields nil.
        async let hrvRaw      = get("/hrv-service/hrv/daily/\(startDate)/\(endDate)")
        async let sleepRows   = fetchSleepStats(startDate: startDate, endDate: endDate)
        async let weightRaw   = get("/weight-service/weight/range/\(startDate)/\(endDate)", query: [("includeAll", "true")])
        async let vo2Raw      = get("/metrics-service/metrics/maxmet/weekly/\(startDate)/\(endDate)")
        async let ftpRaw      = get("/biometric-service/stats/functionalThresholdPower/range/\(startDate)/\(endDate)", query: [("aggregation", "weekly")])
        async let cssRaw      = get("/biometric-service/criticalSwimSpeed/range/\(startDate)/\(endDate)")
        async let lthrRaw     = get("/biometric-service/stats/lactateThresholdHeartRate/range/\(startDate)/\(endDate)", query: thresholdQuery)
        async let ltSpeedRaw  = get("/biometric-service/stats/lactateThresholdSpeed/range/\(startDate)/\(endDate)", query: thresholdQuery)

        let hrvObj     = await hrvRaw as? [String: Any]
        let sleepObj   = await sleepRows
        let weightObj  = await weightRaw as? [String: Any]
        let vo2Arr     = await vo2Raw as? [[String: Any]]
        let ftpArr     = await ftpRaw as? [[String: Any]]
        let cssObj     = await cssRaw as? [String: Any]
        let lthrArr    = await lthrRaw as? [[String: Any]]
        let ltSpeedArr = await ltSpeedRaw as? [[String: Any]]

        var out: [IngestedMetric] = []
        func add(_ key: String, _ unit: String, _ samples: [GarminTransform.DatedValue]) {
            for s in samples {
                out.append(IngestedMetric(metricKey: key, value: s.value, unit: unit, source: "garmin", date: s.date))
            }
        }
        // Wellness — sleep (score, duration, the four stage durations) and the
        // night's resting HR all come from the one sleep-stats range payload.
        add("hrv_overnight", "ms", GarminTransform.parseHrvOvernight(hrvObj))
        let sleep = GarminTransform.parseSleepStats(sleepObj)
        add("sleep_score", "score", sleep["sleep_score"] ?? [])
        add("sleep_duration_h", "hours", sleep["sleep_duration_h"] ?? [])
        add("sleep_deep_h", "hours", sleep["sleep_deep_h"] ?? [])
        add("sleep_light_h", "hours", sleep["sleep_light_h"] ?? [])
        add("sleep_rem_h", "hours", sleep["sleep_rem_h"] ?? [])
        add("sleep_awake_h", "hours", sleep["sleep_awake_h"] ?? [])
        add("resting_hr", "bpm", sleep["resting_hr"] ?? [])
        // Performance
        add("weight_kg", "kg", GarminTransform.parseWeightKg(weightObj))
        add("vo2max_running", "ml_kg_min", GarminTransform.parseVo2Max(vo2Arr, subKey: "generic"))
        add("vo2max_cycling", "ml_kg_min", GarminTransform.parseVo2Max(vo2Arr, subKey: "cycling"))
        add("cycling_ftp", "watts", GarminTransform.parseFtp(ftpArr, series: "cycling"))
        add("running_ftp", "watts", GarminTransform.parseFtp(ftpArr, series: "running"))
        add("swim_css_speed", "m_per_s", GarminTransform.parseCssSpeed(cssObj))
        add("lactate_threshold_hr", "bpm", GarminTransform.parseThresholdHR(lthrArr))
        add("lactate_threshold_speed", "m_per_s", GarminTransform.parseThresholdSpeed(ltSpeedArr))
        return out
    }

    /// Issue a GET and flatten the throwing optional → a single failure yields nil.
    /// Logs the underlying error first so a swallowed range failure (e.g. the
    /// sleep endpoint's "Exceeded max number of days") is still visible in the
    /// unified log rather than silently leaving a metric un-backfilled.
    private func get(_ path: String, query: [(String, String)] = []) async -> Any? {
        do {
            return try await client.connectapi(path, query: query)
        } catch {
            log.error("GET \(path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Sleep-stats range fetch, returned in the `{ "individualStats": [...] }`
    /// envelope `GarminTransform.parseSleepStats` expects. Unlike the other metric
    /// ranges (HRV, weight, biometric thresholds) this endpoint rejects windows
    /// over 28 days with `BadRequestException: Exceeded max number of days`, so a
    /// deep backfill must be split into ≤28-day chunks and their per-day rows
    /// merged — otherwise the whole sleep / resting-HR history is silently dropped.
    private func fetchSleepStats(startDate: String, endDate: String) async -> [String: Any]? {
        let windows = Self.dateWindows(startDate: startDate, endDate: endDate, maxDays: 28)
        // Fire the chunk requests concurrently; row order is irrelevant since the
        // transform keys each row by its own `calendarDate`.
        let chunks = await withTaskGroup(of: String.self) { group -> [[String: Any]] in
            for (start, end) in windows {
                group.addTask {
                    let obj = await self.get("/sleep-service/stats/sleep/daily/\(start)/\(end)") as? [String: Any]
                    return Self.jsonString(obj?["individualStats"] as? [[String: Any]] ?? [])
                }
            }
            var out: [[String: Any]] = []
            for await c in group { out.append(contentsOf: Self.jsonArray(c)) }
            return out
        }
        return chunks.isEmpty ? nil : ["individualStats": chunks]
    }

    /// Split an inclusive `[startDate, endDate]` calendar range (both `yyyy-MM-dd`)
    /// into consecutive windows of at most `maxDays` days each, for endpoints that
    /// cap the per-request range. Returns `[(start, end)]` pairs as `yyyy-MM-dd`.
    static func dateWindows(startDate: String, endDate: String, maxDays: Int) -> [(String, String)] {
        let cal = Calendar.current
        guard maxDays > 0,
              let start = DateFormatter.ymd.date(from: startDate),
              let end = DateFormatter.ymd.date(from: endDate),
              start <= end else { return [(startDate, endDate)] }

        var windows: [(String, String)] = []
        var cursor = start
        while cursor <= end {
            // `maxDays - 1`: an inclusive window of N days spans N-1 day steps.
            let chunkEnd = min(cal.date(byAdding: .day, value: maxDays - 1, to: cursor) ?? end, end)
            windows.append((DateFormatter.ymd.string(from: cursor), DateFormatter.ymd.string(from: chunkEnd)))
            guard let next = cal.date(byAdding: .day, value: 1, to: chunkEnd) else { break }
            cursor = next
        }
        return windows
    }

    // MARK: - get_workouts

    // One planned workout's fetched detail, Sendable so it crosses the task boundary:
    // the raw `workout` payload as a JSON string (nil when both fetches failed) plus the
    // stringified associatedActivityId. Entry building happens on the caller's actor.
    private struct FetchedWorkout: Sendable {
        let id: String
        let detailsJSON: String?
        let assoc: String?
    }

    // JSON round-trip helpers to carry `[String: Any]` payloads across concurrency
    // task boundaries as Sendable strings. `nonisolated` so a non-main-actor task can
    // call them without hopping / passing the dict cross-actor. `jsonString` is also
    // the encode side of the write API — the caller serializes the plan before it
    // crosses into this actor (see `add`/`modifyWorkout`).
    nonisolated static func jsonString(_ obj: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: obj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
    nonisolated private static func jsonObject(_ s: String) -> [String: Any]? {
        s.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    }
    nonisolated private static func jsonArray(_ s: String) -> [[String: Any]] {
        (s.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]) ?? []
    }

    /// `includeCompleted:false` skips the completed-activity fetch — the sync path
    /// (`syncScheduledWorkouts`) mirrors only `scheduled`, and the completed history is
    /// synced separately by `getActivities`, so fetching it here would be redundant.
    func getWorkouts(startDate: String, endDate: String, includeCompleted: Bool = true) async -> String {
        let start = GarminTransform.formatDate(startDate)
        let end = GarminTransform.formatDate(endDate)

        // `scheduled` holds planned workouts (round-trippable into modify_workout,
        // except Garmin Coach's `adaptive_suggestion`s); `completed` holds finished activities. Kept separate so
        // the model never has to filter a mixed list.
        var scheduled: [[String: Any]] = []
        var completed: [[String: Any]] = []
        var seen = Set<String>()

        // Calendar items across every month the window spans, fetched concurrently —
        // Garmin's calendar endpoint is per-month, so a window crossing a boundary (the
        // default look-ahead does) needs one call per month. A failed fetch must surface
        // as an error, never an empty result: `syncScheduledWorkouts` mirrors this list
        // verbatim, so a silent empty would wipe every planned workout.
        // Tasks return each month's items as a JSON string (Sendable) to stay clean
        // across the concurrency boundary.
        let calendarItems: [[String: Any]]
        do {
            let chunks = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
                for (year, month) in Self.monthsSpanned(start: start, end: end) {
                    group.addTask {
                        let cm = Perf.begin("garmin.calendarMonth", "\(year)-\(month)")
                        defer { Perf.end(cm) }
                        let calData = try await self.client.connectapi("/calendar-service/year/\(year)/month/\(month - 1)") as? [String: Any]
                        let items = calData?["calendarItems"] as? [[String: Any]] ?? []
                        return Self.jsonString(items)
                    }
                }
                var out: [String] = []
                for try await c in group { out.append(c) }
                return out
            }
            calendarItems = chunks.flatMap { Self.jsonArray($0) }
        } catch {
            return resultString(success: false, data: nil, message: "Failed to fetch calendar: \(authMessage(error))")
        }

        // First pass (sequential): dedup + split by type. Planned workouts needing a
        // detail fetch are collected as Sendable scalars; activities/GC-plans are built
        // inline (no extra network). Output is date-sorted below, so loop order is free.
        var pending: [(id: String, scheduleId: String?, title: String, sport: String, date: String, coach: Bool)] = []
        for item in calendarItems {
            let itemDate = item["date"] as? String ?? ""
            guard !itemDate.isEmpty, itemDate >= start, itemDate <= end else { continue }
            switch item["itemType"] as? String {
            case "workout":
                guard let workoutId = item["workoutId"] else { continue }
                let id = "\(workoutId)"
                if seen.contains(id) { continue }
                seen.insert(id)
                pending.append((id, item["id"].map { "\($0)" },
                                item["title"] as? String ?? "Scheduled Workout",
                                item["sportTypeKey"] as? String ?? "other", itemDate, false))
            case "activity":
                let id = item["id"].map { "\($0)" } ?? ""
                if id.isEmpty || seen.contains(id) { continue }
                seen.insert(id)
                let elapsed = Coerce.double(item["elapsedDuration"])
                let durMs = Coerce.double(item["duration"])
                let durationMinutes: Any = elapsed.map { Int(($0 / 60).rounded()) }
                    ?? durMs.map { Int(($0 / 60000).rounded()) } ?? NSNull()
                let sport = item["sportTypeKey"] as? String ?? activityTypeToSport((item["activityTypeId"] as? NSNumber)?.intValue) ?? "other"
                completed.append([
                    "id": id, "name": item["title"] as? String ?? "Activity",
                    "date": itemDate, "sport": sport, "duration_minutes": durationMinutes,
                    "description": ""
                ])
            case "fbtAdaptiveWorkout":
                let uuid = item["workoutUuid"] as? String ?? ""
                if uuid.isEmpty || seen.contains(uuid) { continue }
                seen.insert(uuid)
                pending.append((uuid, nil, "[GC] \(item["title"] as? String ?? "Training Plan Workout")",
                                item["sportTypeKey"] as? String ?? "other", itemDate, true))
            default:
                continue
            }
        }

        // Fetch each planned workout's detail concurrently (was the serial bottleneck).
        // Tasks do *only* network and return the raw `workout` payload as a Sendable JSON
        // string; entry building (compactSteps, actor-isolated) runs on the caller below.
        // Prefer the schedule detail (embeds the `workout` payload AND the
        // `associatedActivityId` Garmin sets once completed); fall back to the plain
        // workout detail when there's no schedule id or it carries no payload.
        let fetched = await withTaskGroup(of: FetchedWorkout.self) { group -> [FetchedWorkout] in
            for p in pending {
                group.addTask {
                    var details: [String: Any]?
                    var assoc: String?
                    if p.coach {
                        details = try? await self.client.getAdaptiveWorkout(uuid: p.id)
                    } else if let scheduleId = p.scheduleId {
                        let sf = Perf.begin("garmin.schedFetch", scheduleId)
                        let schedule = try? await self.client.getScheduledWorkout(scheduleId: scheduleId)
                        Perf.end(sf)
                        if let schedule {
                            details = schedule["workout"] as? [String: Any]
                            if let a = schedule["associatedActivityId"], !(a is NSNull) { assoc = "\(a)" }
                        }
                    }
                    if details == nil, !p.coach {
                        let wf = Perf.begin("garmin.wktFetch", p.id)
                        details = try? await self.client.getWorkoutDetails(workoutId: p.id)
                        Perf.end(wf)
                    }
                    return FetchedWorkout(id: p.id, detailsJSON: details.map { Self.jsonString($0) }, assoc: assoc)
                }
            }
            var out: [FetchedWorkout] = []
            for await f in group { out.append(f) }
            return out
        }
        let detailById = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for p in pending {
            let f = detailById[p.id]
            let details = f?.detailsJSON.flatMap { Self.jsonObject($0) }
            var durationMinutes: Any = NSNull()
            var steps: [[String: Any]] = []
            var poolLengthM: Any = NSNull()
            if let details {
                if let est = Coerce.double(details["estimatedDurationInSecs"]) {
                    durationMinutes = Int((est / 60).rounded())
                }
                steps = compactSteps(fromDetails: details, sport: p.sport)
                // Workout payloads store poolLength already in meters (unlike activity
                // summaries, which use cm) — expose as-is.
                if let pool = Coerce.double(details["poolLength"]), pool > 0 {
                    poolLengthM = pool
                }
            }
            // workout_data mirrors the add_workouts/modify_workout shape, so an item can
            // be passed straight back to modify_workout.
            var entry: [String: Any] = [
                "workout_id": p.id, "date": p.date, "adaptive_suggestion": p.coach,
                "workout_data": [
                    "name": p.title, "sport": p.sport, "duration_minutes": durationMinutes,
                    "description": "", "steps": steps, "pool_length": poolLengthM
                ]
            ]
            if let assoc = f?.assoc { entry["associated_activity_id"] = assoc }
            scheduled.append(entry)
        }

        // Completed activities by date — skipped in the sync path (see includeCompleted).
        if includeCompleted, let activities = try? await client.getActivitiesByDate(start: start, end: end) {
            for activity in activities {
                let id = activity["activityId"].map { "\($0)" } ?? ""
                if id.isEmpty || seen.contains(id) { continue }
                seen.insert(id)
                let st = activity["startTimeLocal"] as? String ?? ""
                completed.append([
                    "id": id, "name": activity["activityName"] as? String ?? "Unnamed Activity",
                    "date": st.count >= 10 ? String(st.prefix(10)) : "",
                    "sport": (activity["activityType"] as? [String: Any])?["typeKey"] as? String ?? "Unknown",
                    "duration_minutes": Coerce.double(activity["duration"]).map { Int(($0 / 60).rounded()) } ?? NSNull(),
                    "description": activity["description"] as? String ?? ""
                ])
            }
        }

        scheduled.sort { ($0["date"] as? String ?? "") < ($1["date"] as? String ?? "") }
        completed.sort { ($0["date"] as? String ?? "") < ($1["date"] as? String ?? "") }
        let data: [String: Any] = [
            "period": ["start": start, "end": end],
            "scheduled": scheduled, "completed": completed,
            "scheduled_count": scheduled.count, "completed_count": completed.count
        ]
        return resultString(success: true, data: data, message: "Found \(scheduled.count) scheduled and \(completed.count) completed between \(start) and \(end)")
    }

    /// Every `(year, month)` pair the inclusive `[start, end]` window touches, where
    /// both bounds are `YYYY-MM-DD`. Garmin's calendar endpoint is per-month, so a
    /// window crossing a boundary needs one call per month.
    private static func monthsSpanned(start: String, end: String) -> [(year: Int, month: Int)] {
        func monthIndex(_ ymd: String) -> Int? {
            let parts = ymd.split(separator: "-")
            guard parts.count >= 2, let y = Int(parts[0]), let m = Int(parts[1]) else { return nil }
            return y * 12 + (m - 1)
        }
        guard let lo = monthIndex(start), let hi = monthIndex(end), lo <= hi else { return [] }
        return (lo...hi).map { (year: $0 / 12, month: $0 % 12 + 1) }
    }

    /// Flatten a Garmin workout-details payload into the compact step shape
    /// `PlannedTSS` consumes (see `WorkoutSchedulingTools` add_workout). Repeat groups are
    /// expanded by their iteration count and pace targets (stored by Garmin as
    /// m/s) are converted to seconds (sec/km, or sec/100 m for swims) so they
    /// match the coach-supplied convention.
    private func compactSteps(fromDetails details: [String: Any], sport: String) -> [[String: Any]] {
        let segments = details["workoutSegments"] as? [[String: Any]] ?? []
        let isSwim = WorkoutNormalizer.swimSportKeys.contains(sport)
        // Repeat groups are PRESERVED (emitted as a `repeat` block with
        // `repeat_count`/`repeat_steps`) rather than flattened, so the real
        // "3×12 min" structure survives for the UI. `PlannedTSS` expands them and
        // `GarminWorkoutBuilder` rebuilds them, so this stays symmetric.
        func leaf(_ step: [String: Any]) -> [String: Any] {
            let garminName = step["exerciseName"] as? String
            let category = step["category"] as? String
            if garminName != nil || category != nil {
                var set: [String: Any] = [:]
                let value = Coerce.double(step["endConditionValue"]) ?? 0
                if (step["endCondition"] as? [String: Any])?["conditionTypeKey"] as? String == "reps" {
                    set["reps"] = value
                } else {
                    set["duration_seconds"] = value
                }
                if let kg = Coerce.double(step["weightValue"]), kg > 0 { set["weight_kg"] = kg }
                var exercise: [String: Any] = ["type": "exercise", "sets": [set]]
                if let garminName, let known = ExerciseLibrary.find(garminName: garminName) {
                    exercise["exercise_id"] = known.id
                } else {
                    exercise["exercise_name"] = garminName ?? step["description"] as? String ?? "Exercise"
                    if garminName != nil, let category { exercise["exercise_category"] = category }
                }
                return exercise
            }
            var compact: [String: Any] = [
                "type": (step["stepType"] as? [String: Any])?["stepTypeKey"] as? String ?? "interval"
            ]
            let endKey = (step["endCondition"] as? [String: Any])?["conditionTypeKey"] as? String ?? "time"
            let endValue = Coerce.double(step["endConditionValue"]) ?? 0
            // A lap-button step carries a leftover `endConditionValue` that is no extent.
            if endKey == "lap.button" {
                compact["end_condition"] = "lap_button"
            } else if endKey.contains("distance") {
                compact["distance_meters"] = endValue
            } else {
                compact["duration_seconds"] = endValue
            }
            let targetKey = (step["targetType"] as? [String: Any])?["workoutTargetTypeKey"] as? String ?? "no.target"
            if let low = Coerce.double(step["targetValueOne"]), let high = Coerce.double(step["targetValueTwo"]) {
                switch targetKey {
                case "power.zone":
                    compact["target_type"] = "power"
                    compact["target_low"] = low; compact["target_high"] = high
                case "heart.rate.zone":
                    compact["target_type"] = "heart_rate"
                    compact["target_low"] = low; compact["target_high"] = high
                case "pace.zone" where low > 0 && high > 0:
                    let factor = isSwim ? 100.0 : 1000.0
                    compact["target_type"] = "pace"
                    compact["target_low"] = factor / high   // faster speed ⇒ smaller seconds
                    compact["target_high"] = factor / low
                case "speed.zone" where low > 0 && high > 0:
                    compact["target_type"] = "speed"   // Garmin stores m/s → km/h
                    compact["target_low"] = round1(low * 3.6)
                    compact["target_high"] = round1(high * 3.6)
                case "cadence.zone":
                    compact["target_type"] = "cadence"
                    compact["target_low"] = low; compact["target_high"] = high
                default:
                    break
                }
            }
            return compact
        }
        func walk(_ stepList: [[String: Any]]) -> [[String: Any]] {
            var out: [[String: Any]] = []
            for step in stepList {
                if (step["type"] as? String) == "RepeatGroupDTO" {
                    let iterations = max(1, Coerce.double(step["numberOfIterations"]).map { Int($0) } ?? 1)
                    let children = walk(step["workoutSteps"] as? [[String: Any]] ?? [])
                    out.append(["type": "repeat", "repeat_count": iterations, "repeat_steps": children])
                } else {
                    out.append(leaf(step))
                }
            }
            return out
        }
        var out: [[String: Any]] = []
        for segment in segments { out.append(contentsOf: walk(segment["workoutSteps"] as? [[String: Any]] ?? [])) }
        return out
    }

    // MARK: - delete_workout

    func deleteWorkout(workoutId: String) async -> String {
        do {
            try await client.deleteWorkout(workoutId: workoutId)
            return resultString(success: true, data: ["deleted_workout_id": workoutId], message: "Successfully deleted workout \(workoutId)")
        } catch {
            return resultString(success: false, data: nil, message: "Failed to delete workout \(workoutId): \(authMessage(error))")
        }
    }

    // MARK: - add_workouts (single add)

    func addWorkout(workoutJSON: String, date: String) async -> String {
        do {
            let workoutData = Self.jsonObject(workoutJSON) ?? [:]
            let targetDate = GarminTransform.formatDate(date)
            let sport = Coerce.token(workoutData["sport"] as? String, default: "other")
            let sportType = GarminMappings.workoutSportTypes[sport] ?? GarminMappings.workoutSportTypes["other"]!
            let json = GarminWorkoutBuilder.buildWorkoutJSON(workoutData, sportType: sportType, sport: sport)
            let created = try await client.uploadWorkout(json)
            let workoutId = created?["workoutId"].map { "\($0)" }
            if let workoutId { try await client.scheduleWorkout(workoutId: workoutId, date: targetDate) }
            let data: [String: Any] = [
                "workout_id": workoutId ?? NSNull(), "name": workoutData["name"] ?? NSNull(),
                "date": targetDate, "sport": sport
            ]
            return resultString(success: true, data: data, message: "Created and scheduled '\(workoutData["name"] as? String ?? "Workout")' for \(targetDate)")
        } catch {
            return resultString(success: false, data: nil, message: "Failed to add workout: \(authMessage(error))")
        }
    }

    // MARK: - move_workout

    func moveWorkout(workoutId: String, toDate: String, fromDate: String?) async -> String {
        let target = GarminTransform.formatDate(toDate)
        do {
            // Find the workout's current scheduled occurrence: its date and the
            // calendar item's `id` (the schedule-occurrence id, distinct from the
            // workout template id) so we can delete the OLD occurrence. Garmin's
            // POST /schedule is additive (it adds an occurrence, it does not move
            // one), so a real move must unschedule the source occurrence — otherwise
            // the workout lingers on both days and the next sync snaps it back.
            var sourceDate: String?
            var scheduleId: String?
            var workoutName = "Workout \(workoutId)"

            // Scan just the source month when given (fast path); otherwise the next
            // few months from today, which covers typical "this/next week" moves.
            let months: [(Int, Int)]
            if let fromDate {
                let p = GarminTransform.formatDate(fromDate).split(separator: "-")
                months = (p.count >= 2 ? [(Int(p[0]) ?? 0, Int(p[1]) ?? 0)] : []).filter { $0.0 > 0 && $0.1 > 0 }
            } else {
                let cal = Calendar.current
                months = (0...2).compactMap { offset in
                    guard let d = cal.date(byAdding: .month, value: offset, to: Date()) else { return nil }
                    let c = cal.dateComponents([.year, .month], from: d)
                    guard let y = c.year, let m = c.month else { return nil }
                    return (y, m)
                }
            }

            outer: for (year, month) in months {
                guard let calData = try? await client.connectapi("/calendar-service/year/\(year)/month/\(month - 1)") as? [String: Any],
                      let items = calData["calendarItems"] as? [[String: Any]] else { continue }
                for item in items where (item["itemType"] as? String) == "workout"
                    && item["workoutId"] != nil && "\(item["workoutId"]!)" == workoutId {
                    sourceDate = item["date"] as? String
                    scheduleId = item["id"].map { "\($0)" }
                    workoutName = item["title"] as? String ?? workoutName
                    break outer
                }
            }

            // Schedule on the new date first; only then drop the old occurrence,
            // so a failure to schedule never leaves the workout unscheduled.
            try await client.scheduleWorkout(workoutId: workoutId, date: target)
            if let scheduleId {
                try? await client.unscheduleWorkout(scheduleId: scheduleId)
            }
            let data: [String: Any] = ["workout_id": workoutId, "workout_name": workoutName, "from_date": sourceDate ?? NSNull(), "to_date": target]
            return resultString(success: true, data: data, message: "Moved '\(workoutName)' to \(target)")
        } catch {
            return resultString(success: false, data: nil, message: "Failed to move workout: \(authMessage(error))")
        }
    }

    // MARK: - modify_workout

    /// Edit an existing workout's content in place via PUT. The schedule
    /// occurrence (id + date) is untouched — date changes belong to moveWorkout.
    func modifyWorkout(workoutId: String, workoutJSON: String) async -> String {
        do {
            let workoutData = Self.jsonObject(workoutJSON) ?? [:]
            guard let existing = try await client.getWorkoutDetails(workoutId: workoutId) else {
                return resultString(success: false, data: nil, message: "Workout \(workoutId) not found")
            }
            let existingSportKey = (existing["sportType"] as? [String: Any])?["sportTypeKey"] as? String
            let sport = Coerce.token(workoutData["sport"] as? String ?? existingSportKey, default: "other")
            let sportType = GarminMappings.workoutSportTypes[sport] ?? GarminMappings.workoutSportTypes["other"]!

            var json: [String: Any]
            if workoutData["steps"] != nil {
                // Structural edit: rebuild the payload from the new definition.
                json = GarminWorkoutBuilder.buildWorkoutJSON(workoutData, sportType: sportType, sport: sport)
            } else {
                // Lightweight edit: keep the existing payload and override only the
                // provided top-level fields, preserving the existing step ids.
                json = existing
                if let name = workoutData["name"] as? String { json["workoutName"] = name }
                if let desc = workoutData["description"] as? String { json["description"] = desc }
            }
            // Garmin's PUT requires the identity fields in the body.
            json["workoutId"] = Int(workoutId) ?? existing["workoutId"] ?? workoutId
            if let ownerId = existing["ownerId"] { json["ownerId"] = ownerId }

            _ = try await client.updateWorkout(workoutId: workoutId, json: json)

            let name = workoutData["name"] as? String ?? existing["workoutName"] as? String ?? "Workout"
            let data: [String: Any] = ["workout_id": workoutId, "name": name, "sport": sport]
            return resultString(success: true, data: data, message: "Updated '\(name)'")
        } catch {
            return resultString(success: false, data: nil, message: "Failed to modify workout \(workoutId): \(authMessage(error))")
        }
    }

    // MARK: - Taking over a workout made in Garmin Connect

    func takeOverObstacle(workoutId: String) async -> String? {
        do {
            guard let details = try await client.getWorkoutDetails(workoutId: workoutId) else { return "Garmin no longer has this workout." }
            return Self.isManagedElsewhere(details)
                ? "This workout belongs to a training plan or another app, which would change it again. Save it as a template and repeat that."
                : nil
        } catch {
            return "Garmin couldn’t be asked about this workout: \(authMessage(error))"
        }
    }

    /// Whether a workout payload names an owner besides the athlete: a Garmin training
    /// plan, or the service that sent it.
    static func isManagedElsewhere(_ details: [String: Any]) -> Bool {
        ["trainingPlanId", "atpPlanId", "workoutProvider", "consumer"].contains { key in details[key].map { !($0 is NSNull) } ?? false }
    }

    // MARK: - sync_user_settings

    /// Returns (renderedString, settings). `settings` is nil on failure.
    ///
    /// Scoped to what the range endpoints (see `fetchMetricHistory`) do NOT
    /// provide: HR zones + max HR, and power zones (bucketed from the current
    /// cycling FTP). The dated FTP/VO2max/threshold/CSS/weight time series are
    /// owned by `fetchMetricHistory`; `cycling_ftp` is read here only to derive
    /// the power-zone bands and is not emitted as a metric.
    func syncUserSettings() async -> sending (text: String, settings: [String: Any]?) {
        var settings: [String: Any] = [:]

        // The two independent endpoints fire concurrently (they were serial).
        async let hrZonesRaw = get("/biometric-service/heartRateZones")
        async let ftpRaw = get("/biometric-service/biometric/latestFunctionalThresholdPower/CYCLING")

        if let hrZones = await hrZonesRaw as? [[String: Any]], !hrZones.isEmpty {
            let defaultZones = hrZones.first { ($0["sport"] as? String) == "DEFAULT" } ?? hrZones[0]
            if let maxHR = (defaultZones["maxHeartRateUsed"] as? NSNumber)?.intValue { settings["max_hr"] = maxHR }
            func z(_ key: String) -> Int { (defaultZones[key] as? NSNumber)?.intValue ?? 0 }
            settings["hr_zones"] = zoneBands([
                0, z("zone2Floor"), z("zone3Floor"), z("zone4Floor"), z("zone5Floor"), z("maxHeartRateUsed")
            ])
        }

        // Power zones are bucketed from the current cycling FTP. The FTP series
        // itself comes from fetchMetricHistory, so we read the latest value only.
        if let dict = await ftpRaw as? [String: Any],
           let value = (dict["functionalThresholdPower"] as? NSNumber)?.intValue, value > 0 {
            let f = Double(value)
            let bounds = [0, 0.55, 0.75, 0.90, 1.05, 1.20].map { Int((f * $0).rounded()) }
            settings["power_zones"] = zoneBands(bounds)
        }

        if settings.isEmpty {
            return (resultString(success: false, data: nil, message: "Could not retrieve HR/power zones from Garmin"), nil)
        }
        let message = "Synced training zones from Garmin: "
            + "maxHR=\(settings["max_hr"].map { "\($0)" } ?? "N/A") bpm, "
            + "HR zones \(settings["hr_zones"] != nil ? "✓" : "—"), "
            + "power zones \(settings["power_zones"] != nil ? "✓" : "—")"
        return (resultString(success: true, data: settings, message: message), settings)
    }
}
