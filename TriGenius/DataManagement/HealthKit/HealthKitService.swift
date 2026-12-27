import Foundation
import HealthKit
import CoreLocation

// MARK: - HealthKit Service
//
// Provides training & health data to the AI coach via HealthKit.
// Replaces the Garmin integration from the Python app.

final class HealthKitService {
    static let shared = HealthKitService()
    private let store = HKHealthStore()

    private init() {}

    /// Accumulator for a HealthKit series/route query's result blocks. HealthKit
    /// delivers a query's callbacks serially on its own queue, so the unchecked
    /// mutation is race-free — the box only exists to satisfy Sendable capture
    /// checking for what a `withCheckedContinuation` handler accumulates into.
    private nonisolated final class SeriesBox<Element>: @unchecked Sendable {
        var items: [Element] = []
        var didResume = false
    }

    // MARK: - Authorization

    /// The app's only HealthKit request. Asking for a type's read and write access
    /// in separate requests can revoke the one left out, so once write access has
    /// been granted every request carries both, and one that would ask nothing isn't
    /// made. `recording` — a live strength workout — is what first asks for write access.
    func requestAuthorization(recording: Bool = false) async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw HKServiceError.notAvailable
        }

        let recorded: Set<HKSampleType> = [.workoutType(), HKQuantityType(.heartRate)]
        let imported: Set<HKObjectType> = [
            HKObjectType.workoutType(),
            HKQuantityType(.heartRate),
            HKQuantityType(.restingHeartRate),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.stepCount),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.distanceWalkingRunning),
            HKQuantityType(.distanceCycling),
            HKQuantityType(.distanceSwimming),
            HKQuantityType(.runningSpeed),
            HKQuantityType(.runningPower),
            HKQuantityType(.runningVerticalOscillation),
            HKQuantityType(.runningGroundContactTime),
            HKQuantityType(.runningStrideLength),
            HKQuantityType(.cyclingSpeed),
            HKQuantityType(.cyclingPower),
            HKQuantityType(.cyclingCadence),
            HKQuantityType(.swimmingStrokeCount),
            HKQuantityType(.oxygenSaturation),
            HKQuantityType(.respiratoryRate),
            HKQuantityType(.cyclingFunctionalThresholdPower),
            HKQuantityType(.vo2Max),
            HKQuantityType(.bodyMass),
            HKCategoryType(.sleepAnalysis),
            HKSeriesType.workoutRoute()
        ]

        let imports = !recording || AppSettings.storedReadSources().contains(.appleHealth)
        // Not `!= .notDetermined`: a read-only answer already reads as sharing denied.
        let writes = recording || store.authorizationStatus(for: .workoutType()) == .sharingAuthorized
        let share: Set<HKSampleType> = writes ? recorded : []
        let read: Set<HKObjectType> = imports ? imported : recorded
        guard try await store.statusForAuthorizationRequest(toShare: share, read: read) != .unnecessary else { return }
        try await store.requestAuthorization(toShare: share, read: read)
    }

    // MARK: - Recent Workouts

    /// `since` bounds the query to workouts on/after that date — used by the
    /// incremental sync so only new activities are fetched. Garmin-authored mirrors
    /// are dropped here (see `isGarmin`), and so are TriGenius's own live strength
    /// workouts, already stored as their `app:` activity; the rich per-workout
    /// record is built by `normalizedRecord(for:)`.
    func fetchWorkouts(count: Int = 10, since: Date? = nil) async throws -> [HKWorkout] {
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let predicate = since.map { HKQuery.predicateForSamples(withStart: $0, end: nil) }
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: .workoutType(),
                predicate: predicate,
                limit: count,
                sortDescriptors: [sort]
            ) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                let workouts = (samples as? [HKWorkout] ?? [])
                    .filter { !HealthKitService.isGarmin($0)
                        && $0.sourceRevision.source.bundleIdentifier != Bundle.main.bundleIdentifier }
                continuation.resume(returning: workouts)
            }
            store.execute(query)
        }
    }

    /// The Apple Health workout this app recorded for the live strength session begun at `start`.
    func liveWorkout(startedAt start: Date) async -> HKWorkout? {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: .default()),
            HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-1), end: start.addingTimeInterval(1), options: .strictStartDate),
        ])
        return await withCheckedContinuation { continuation in
            store.execute(HKSampleQuery(sampleType: .workoutType(), predicate: predicate, limit: 1, sortDescriptors: nil) { _, samples, _ in
                continuation.resume(returning: samples?.first as? HKWorkout)
            })
        }
    }

    /// Deletes that workout and the heart rate this app saved with it, which would outlive it.
    func deleteLiveWorkout(startedAt start: Date) async {
        guard let workout = await liveWorkout(startedAt: start) else { return }
        _ = try? await store.deleteObjects(of: HKQuantityType(.heartRate), predicate: HKQuery.predicateForObjects(from: workout))
        try? await store.delete(workout)
    }

    /// Recent workouts as scored-ready DTOs. The store scores TSS and buckets the
    /// zone streams at ingest, against the thresholds current on each workout's date.
    func fetchActivities(count: Int = 10, since: Date? = nil,
                         progress: SyncProgressHandler? = nil) async throws -> [IngestedActivity] {
        let workouts = try await fetchWorkouts(count: count, since: since)
        var out: [IngestedActivity] = []
        for (i, workout) in workouts.enumerated() {
            await progress?(i, workouts.count)
            if let dto = try await ingestDTO(for: workout) { out.append(dto) }
        }
        await progress?(workouts.count, workouts.count)
        return out
    }

    /// One workout by UUID, re-read fresh from Apple Health — the detail view's
    /// debug refetch. Nil when the workout no longer exists.
    func fetchActivity(uuid: UUID) async throws -> IngestedActivity? {
        let workout: HKWorkout? = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: .workoutType(),
                predicate: HKQuery.predicateForObject(with: uuid),
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: (samples as? [HKWorkout])?.first)
            }
            store.execute(query)
        }
        guard let workout else { return nil }
        return try await ingestDTO(for: workout)
    }

    /// One workout as an unscored `IngestedActivity` (mirrors `GarminService.ingestDTO`);
    /// the store computes TSS + effective distance from `detailsJSON` at ingest. Nil
    /// without an id/date.
    private func ingestDTO(for workout: HKWorkout) async throws -> IngestedActivity? {
        let (rec, powerCurveJSON, paceCurveJSON, streamsData, zoneSamples) = try await normalizedRecord(for: workout)
        let legs = await segmentsJSON(for: workout)
        guard let id = rec["id"] as? String,
              let dateStr = rec["date"] as? String, let date = DateFormatter.ymd.date(from: dateStr) else { return nil }
        let detailsJSON = (try? JSONSerialization.data(withJSONObject: rec))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return IngestedActivity(
            id: "healthkit:\(id)",
            source: "healthkit",
            date: date,
            sport: rec["sport"] as? String ?? "unknown",
            name: rec["name"] as? String ?? "Activity",
            durationMinutes: (rec["duration_minutes"] as? NSNumber)?.doubleValue ?? 0,
            distanceKm: (rec["distance_km"] as? NSNumber)?.doubleValue ?? 0,
            detailsJSON: detailsJSON,
            powerCurveJSON: powerCurveJSON,
            paceCurveJSON: legs.json.isEmpty ? paceCurveJSON : legs.paceCurveJSON,
            streamsData: streamsData,
            segmentsJSON: legs.json,
            zoneSamples: zoneSamples,
            legZoneSamples: legs.zoneSamples
        )
    }

    // MARK: - Normalized per-workout record
    //
    // The HealthKit analogue of `GarminService.formatActivityRecord`: reads the rich
    // statistics + streams Apple Health stores (avg/max HR, cadence, power, speed,
    // elevation, normalized power/pace) into the shared `detailsJSON` schema the
    // detail view and `TSSCalculator` consume. Brand-specific extraction lives here,
    // in the source layer — the store scores TSS from the result and buckets the
    // returned `ZoneSamples` into time-in-zone.

    /// The sample window a record is built from: a whole workout, or one leg of a
    /// multisport session. A leg is scoped by *date* — HealthKit associates every
    /// sample with the parent workout, so the object predicate can't narrow it.
    struct SampleScope {
        let workout: HKWorkout
        let activity: HKWorkoutActivity?

        var start: Date { activity?.startDate ?? workout.startDate }
        var end: Date { activity?.endDate ?? workout.endDate }
        var duration: TimeInterval { activity == nil ? workout.duration : end.timeIntervalSince(start) }
        var activityType: HKWorkoutActivityType {
            activity?.workoutConfiguration.activityType ?? workout.workoutActivityType
        }
        var metadata: [String: Any]? { activity?.metadata ?? workout.metadata }
        var objectPredicate: NSPredicate? {
            activity == nil ? HKQuery.predicateForObjects(from: workout) : nil
        }
        func statistics(for type: HKQuantityType) -> HKStatistics? {
            activity.map { $0.statistics(for: type) } ?? workout.statistics(for: type)
        }
    }

    func normalizedRecord(for workout: HKWorkout, activity: HKWorkoutActivity? = nil) async throws
        -> (record: [String: Any], powerCurveJSON: String, paceCurveJSON: String, streamsData: Data, zoneSamples: ZoneSamples) {
        var powerCurveJSON = ""
        var paceCurveJSON = ""
        var zoneSamples: ZoneSamples = [:]
        let scope = SampleScope(workout: workout, activity: activity)
        let sport = Self.sportName(for: scope.activityType)
        let family = SportFamily(sportKey: sport)
        let durationMin = scope.duration / 60
        // A leg carries no `totalDistance` of its own; it comes from the distance
        // type of its own discipline (a transition has none — stays nil).
        let legDistanceType: HKQuantityTypeIdentifier? = switch family {
        case .run: .distanceWalkingRunning
        case .bike: .distanceCycling
        case .swim: .distanceSwimming
        case .strength, .other: nil
        }
        let distanceM = activity == nil
            ? workout.totalDistance?.doubleValue(for: .meter())
            : legDistanceType.flatMap { scope.statistics(for: HKQuantityType($0))?.sumQuantity()?.doubleValue(for: .meter()) }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let mps = HKUnit.meter().unitDivided(by: .second())
        let rpm = HKUnit.count().unitDivided(by: .minute())

        func avg(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            scope.statistics(for: HKQuantityType(id))?.averageQuantity()?.doubleValue(for: unit)
        }
        func peak(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            scope.statistics(for: HKQuantityType(id))?.maximumQuantity()?.doubleValue(for: unit)
        }
        func total(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Double? {
            scope.statistics(for: HKQuantityType(id))?.sumQuantity()?.doubleValue(for: unit)
        }

        var data: [String: Any] = [
            "id": workout.uuid.uuidString,
            "name": sport,
            "date": DateFormatter.ymd.string(from: scope.start),
            "time": Self.clock.string(from: scope.start),
            "end_time": Self.clock.string(from: scope.end),
            "sport": sport,
            "duration_minutes": round1(durationMin),
            "distance_km": distanceM.map { round2($0 / 1000) } ?? NSNull(),
            "calories": total(.activeEnergyBurned, .kilocalorie()).map { Int($0.rounded()) } ?? NSNull(),
            "avg_hr": avg(.heartRate, bpm).map { Int($0.rounded()) } ?? NSNull(),
            "max_hr": peak(.heartRate, bpm).map { Int($0.rounded()) } ?? NSNull(),
        ]
        if let ascended = (scope.metadata?[HKMetadataKeyElevationAscended] as? HKQuantity)?
            .doubleValue(for: .meter()), ascended > 0 {
            data["elevation_gain_m"] = Int(ascended.rounded())
        }
        // High-res HR stream (≈ 1 s): feeds the zone bucketing at ingest and the
        // heart-rate stream for the detail chart.
        let start = scope.start
        let hrSeries = (try? await fetchHeartRateSeries(during: scope)) ?? []
        var metrics: [WorkoutStreams.Metric: [(offset: Double, value: Double)]] = [:]
        if !hrSeries.isEmpty {
            let hrPoints: [(offset: Double, value: Double)] = hrSeries.map { ($0.date.timeIntervalSince(start), $0.bpm) }
            metrics[.heartRate] = hrPoints
            zoneSamples[.heartRate] = ZoneBucketing.durationSamples(hrPoints)
        }

        switch family {
        case .run:
            var running: [String: Any] = [:]
            if let steps = total(.stepCount, .count()), durationMin > 0 {
                running["avg_cadence_spm"] = Int((steps / durationMin).rounded())
            }
            if let power = avg(.runningPower, .watt()) { running["avg_power_w"] = Int(power.rounded()) }
            let cm = HKUnit.meterUnit(with: .centi), ms = HKUnit.secondUnit(with: .milli)
            if let cm = avg(.runningVerticalOscillation, cm) { running["avg_vertical_oscillation_cm"] = round1(cm) }
            if let ms = avg(.runningGroundContactTime, ms) { running["avg_ground_contact_time_ms"] = Int(ms.rounded()) }
            if let cm = avg(.runningStrideLength, cm) { running["avg_stride_length_cm"] = Int(cm.rounded()) }
            for (metric, id, unit): (WorkoutStreams.Metric, HKQuantityTypeIdentifier, HKUnit) in [
                (.verticalOscillation, .runningVerticalOscillation, cm),
                (.groundContactTime, .runningGroundContactTime, ms),
                (.strideLength, .runningStrideLength, cm),
            ] {
                let series = (try? await quantityIntervalSeries(id, unit: unit, during: scope)) ?? []
                if !series.isEmpty { metrics[metric] = Self.streamSamples(series, from: start) }
            }
            // Normalized graded pace (sec/km) for rTSS — true NGP, from the running-speed
            // (or distance) stream grade-adjusted via the GPS route, through the shared
            // `GradeAdjustedPace` / `NormalizedStream`. Left absent when no usable stream
            // exists — never substituted with the average pace (that is a different
            // number, not a normalized one). One fetch feeds NGP and the speed stream
            // (the chart carries the RAW moving speed — grade adjustment is a scoring
            // transform, not a measurement).
            if let stream = try? await speedStream(during: scope) {
                zoneSamples[.pace] = stream.samples
                if let normSpeed = NormalizedStream.normalized(stream.samples), normSpeed > 0 {
                    running["normalized_pace_s_per_km"] = round1(1000.0 / normSpeed)
                }
                if !stream.raw.isEmpty {
                    metrics[.speed] = Self.streamSamples(
                        stream.raw.map { (start: $0.start, duration: $0.seconds, value: $0.speed) }, from: start)
                }
            }
            let power = (try? await quantityIntervalSeries(.runningPower, unit: .watt(), during: scope)) ?? []
            if !power.isEmpty { metrics[.power] = Self.streamSamples(power, from: start) }
            let steps = ((try? await quantityIntervalSeries(.stepCount, unit: .count(), during: scope)) ?? [])
                .filter { $0.duration > 0 }
                .map { (start: $0.start, duration: $0.duration, value: $0.value / $0.duration * 60) }
            if !steps.isEmpty { metrics[.cadence] = Self.streamSamples(steps, from: start) }
            if !running.isEmpty { data["running"] = running }
        case .bike:
            var cycling: [String: Any] = [:]
            if let speed = avg(.cyclingSpeed, mps), speed > 0 { cycling["avg_speed_kmh"] = round1(speed * 3.6) }
            if let speed = peak(.cyclingSpeed, mps), speed > 0 { cycling["max_speed_kmh"] = round1(speed * 3.6) }
            if let power = avg(.cyclingPower, .watt()) { cycling["avg_power_w"] = Int(power.rounded()) }
            if let power = peak(.cyclingPower, .watt()) { cycling["max_power_w"] = Int(power.rounded()) }
            if let cadence = avg(.cyclingCadence, rpm) { cycling["avg_cadence_rpm"] = Int(cadence.rounded()) }
            // The power stream (when a power meter recorded one) feeds two derived
            // values: normalized power for power-TSS — zeros kept, coasting counts
            // toward NP (the TrainingPeaks convention; unlike pace, where a stop is
            // not "slow running"), each reading covering its own real interval — and
            // the max-mean power curve. Absent NP, TSS falls back to HR zones.
            let series = (try? await quantityIntervalSeries(.cyclingPower, unit: .watt(), during: scope)) ?? []
            let powerSamples = series.map { (value: $0.value, seconds: $0.duration) }
            zoneSamples[.power] = powerSamples
            if let np = NormalizedStream.normalized(powerSamples) {
                cycling["normalized_power_w"] = Int(np.rounded())
            }
            powerCurveJSON = PowerCurve.encode(PowerCurve.maxMeans(segments: Self.powerSegments(series)))
            if !series.isEmpty { metrics[.power] = Self.streamSamples(series, from: start) }
            let speed = ((try? await quantityIntervalSeries(.cyclingSpeed, unit: mps, during: scope)) ?? [])
                .filter { $0.value >= 0 }
            if !speed.isEmpty { metrics[.speed] = Self.streamSamples(speed, from: start) }
            let cadence = (try? await quantityIntervalSeries(.cyclingCadence, unit: rpm, during: scope)) ?? []
            if !cadence.isEmpty { metrics[.cadence] = Self.streamSamples(cadence, from: start) }
            if !cycling.isEmpty { data["cycling"] = cycling }
        case .swim:
            var swimming: [String: Any] = [:]
            if let lap = (workout.metadata?[HKMetadataKeyLapLength] as? HKQuantity)?.doubleValue(for: .meter()), lap > 0 {
                swimming["pool_length_m"] = round1(lap)
            }
            if let strokes = total(.swimmingStrokeCount, .count()) { swimming["total_strokes"] = Int(strokes.rounded()) }
            if let distanceM, distanceM > 0, durationMin > 0 {
                let secPer100 = (durationMin * 60) / (distanceM / 100)
                swimming["avg_pace_per_100m"] = MMSS.format(secPer100)
            }
            if !swimming.isEmpty { data["swimming"] = swimming }
        case .strength, .other:
            break
        }
        // Track and altitude profile from the GPS route (outdoor run/ride/hike only).
        if family == .run || family == .bike || scope.activityType == .hiking,
           let route = try? await routeLocations(during: scope), route.count >= 2 {
            let offsets = route.map { $0.timestamp.timeIntervalSince(start) }
            metrics[.elevation] = zip(offsets, route).map { ($0, $1.altitude) }
            metrics[.latitude] = zip(offsets, route).map { ($0, $1.coordinate.latitude) }
            metrics[.longitude] = zip(offsets, route).map { ($0, $1.coordinate.longitude) }
        }
        if family == .run {
            let distance = (try? await distanceReadings(during: scope)) ?? []
            if !distance.isEmpty { metrics[.distance] = distance.map { ($0.seconds, $0.meters) } }
            paceCurveJSON = PaceCurve.encode(PaceCurve.efforts(distance, hasTrack: metrics[.latitude] != nil))
        }
        return (data, powerCurveJSON, paceCurveJSON,
                WorkoutStreams.encode(spanSeconds: scope.duration, metrics: metrics), zoneSamples)
    }

    /// The legs of a multisport session (`.swimBikeRun` and the transitions in
    /// between), each shaped by `normalizedRecord` exactly like a standalone
    /// workout — so a leg scores the same TSS it would on its own. "" when this
    /// workout isn't multisport; a single-activity workout is not a session.
    /// Returns the encoded legs, the run legs' pace curve and each leg's own zone
    /// streams, keyed by its `sourceId` — the key `TSSScoring.scoreSegments` looks the
    /// samples up by.
    private func segmentsJSON(for workout: HKWorkout) async
        -> (json: String, paceCurveJSON: String, zoneSamples: [String: ZoneSamples]) {
        let activities = workout.workoutActivities
        guard activities.count > 1 else { return ("", "", [:]) }
        var segments: [WorkoutSegment] = []
        var paceCurves: [PaceCurve.Efforts] = []
        var zones: [String: ZoneSamples] = [:]
        for (index, activity) in activities.enumerated() {
            guard let (rec, _, legPace, _, legZones) = try? await normalizedRecord(
                for: workout, activity: activity) else { continue }
            var details = rec
            let id = "\(workout.uuid.uuidString)#\(index)"
            details["id"] = id
            zones[id] = legZones
            if let pace = PaceCurve.decode(legPace) { paceCurves.append(pace) }
            segments.append(WorkoutSegment(
                offsetSeconds: activity.startDate.timeIntervalSince(workout.startDate),
                sourceId: id,
                details: details))
        }
        return (WorkoutSegments.encode(segments), PaceCurve.encode(legs: paceCurves), zones)
    }

    /// Offset samples for `WorkoutStreams`: each interval reading repeated once per
    /// whole second it covers (mirroring `powerSegments`' 1 Hz expansion), offset
    /// from the workout start.
    private static func streamSamples(_ series: [(start: Date, duration: TimeInterval, value: Double)],
                                      from startDate: Date) -> [(offset: Double, value: Double)] {
        var samples: [(offset: Double, value: Double)] = []
        for reading in series {
            let base = reading.start.timeIntervalSince(startDate)
            for s in 0..<max(1, Int(reading.duration.rounded())) {
                samples.append((base + Double(s), reading.value))
            }
        }
        return samples
    }

    /// Expand the interval power series into contiguous 1 Hz segments (the shared
    /// `PowerCurve.maxMeans` input): each reading repeats once per whole second it
    /// covers, a >1 s gap between consecutive readings starts a new segment.
    private static func powerSegments(_ series: [(start: Date, duration: TimeInterval, value: Double)]) -> [[Double]] {
        var segments: [[Double]] = []
        var current: [Double] = []
        var previousEnd: Date?
        for sample in series {
            if let previousEnd, sample.start.timeIntervalSince(previousEnd) > 1, !current.isEmpty {
                segments.append(current)
                current = []
            }
            current.append(contentsOf: Array(repeating: sample.value, count: Int(sample.duration.rounded())))
            previousEnd = sample.start.addingTimeInterval(sample.duration)
        }
        if !current.isEmpty { segments.append(current) }
        return segments
    }

    /// Provenance of a run's normalized pace, recomputed live for the debug export so
    /// the speed-stream inputs are attached to the exact workout (no log correlation).
    /// Run workouts only; nil otherwise.
    func speedStreamDiagnostics(forWorkoutID id: String) async -> [String: Any]? {
        guard let workout = try? await fetchWorkout(id: id),
              SportFamily(sportKey: Self.sportName(for: workout.workoutActivityType)) == .run,
              let stream = try? await speedStream(during: SampleScope(workout: workout, activity: nil))
        else { return nil }
        var d = NormalizedStream.diagnostics(stream.samples)
        d["source"] = stream.source
        if let m = d["mean_value"] as? Double, m > 0 { d["mean_pace_s_per_km"] = round1(1000.0 / m) }
        if let n = d["normalized_value"] as? Double, n > 0 { d["normalized_pace_s_per_km"] = round1(1000.0 / n) }
        return d
    }

    /// Grade-adjusted moving-speed samples for a run — each speed reading (m/s) turned
    /// into its equivalent FLAT speed (`GradeAdjustedPace`, true NGP) and paired with
    /// the `seconds` of real time it covers (its own measurement interval) — plus which
    /// stream they came from: the device's running-speed series when present, else the
    /// distance series turned into per-interval speed. Both carry HealthKit's own
    /// per-sample interval, so the durations sum to MOVING time (the average's basis)
    /// and the normalizer's window is real seconds. The gradient at each sample comes
    /// from the GPS route's altitude over the distance the speed samples cover (outdoor
    /// runs); without a route every grade is 0, so the result reduces to plain
    /// normalized speed. Stopped readings (≤ 0) are dropped: a running pace is over
    /// moving time, and counting paused time pulls the normalized speed below the moving
    /// average (impossible for a real normalized value). Empty when neither stream exists.
    private func speedStream(during scope: SampleScope) async throws
        -> (source: String, raw: [(start: Date, speed: Double, seconds: Double)], samples: [NormalizedStream.Sample]) {
        let mps = HKUnit.meter().unitDivided(by: .second())
        let running = try await quantityIntervalSeries(.runningSpeed, unit: mps, during: scope)
            .filter { $0.duration > 0 && $0.value > 0 }
        let source: String
        let series: [(start: Date, speed: Double, seconds: Double)]
        if !running.isEmpty {
            source = "runningSpeed"
            series = running.map { (start: $0.start, speed: $0.value, seconds: $0.duration) }
        } else {
            // No speed series: per-interval speed from the distance stream (a paused
            // interval covers ~0 distance → ~0 speed → dropped by the same moving filter).
            source = "distanceWalkingRunning"
            series = try await quantityIntervalSeries(.distanceWalkingRunning, unit: .meter(), during: scope)
                .filter { $0.duration > 0 && $0.value > 0 }
                .map { (start: $0.start, speed: $0.value / $0.duration, seconds: $0.duration) }
        }
        guard !series.isEmpty else { return (source, [], []) }
        let raw = series.sorted { $0.start < $1.start }

        let route = ((try? await routeLocations(during: scope)) ?? []).sorted { $0.timestamp < $1.timestamp }
        let grades = route.isEmpty ? Array(repeating: 0, count: raw.count) : GradeAdjustedPace.smoothedGrades(raw.map {
            (speed: $0.speed, seconds: $0.seconds, altitude: Self.altitude(at: $0.start, on: route))
        })
        let paired = zip(raw, grades).map { (speed: $0.speed, grade: $1, seconds: $0.seconds) }
        return (source + (route.isEmpty ? "" : "+route"), raw, GradeAdjustedPace.adjusted(paired))
    }

    /// Altitude of the last route point at/before `time` — the first one's for a sample
    /// before the GPS lock. `route` is sorted by timestamp and non-empty.
    private static func altitude(at time: Date, on route: [CLLocation]) -> Double {
        var lo = 0, hi = route.count - 1, found = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if route[mid].timestamp <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return route[found].altitude
    }

    /// The workout's GPS route as `CLLocation`s (altitude + timestamp), via the
    /// `workoutRoute` series sample. Empty when the workout has no route (indoor).
    private func routeLocations(during scope: SampleScope) async throws -> [CLLocation] {
        let routes: [HKWorkoutRoute] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: HKSeriesType.workoutRoute(),
                                      predicate: scope.objectPredicate ?? HKQuery.predicateForSamples(withStart: scope.start, end: scope.end),
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: (samples as? [HKWorkoutRoute]) ?? [])
            }
            store.execute(query)
        }
        guard let route = routes.first else { return [] }
        return try await withCheckedThrowingContinuation { continuation in
            let box = SeriesBox<CLLocation>()
            let query = HKWorkoutRouteQuery(route: route) { _, locations, done, error in
                if let error {
                    if !box.didResume { box.didResume = true; continuation.resume(throwing: error) }
                    return
                }
                if let locations { box.items.append(contentsOf: locations) }
                if done, !box.didResume { box.didResume = true; continuation.resume(returning: box.items) }
            }
            store.execute(query)
        }
    }

    /// Like `quantitySeries`, but keeps each point's interval duration — needed to
    /// turn an accumulating quantity (distance per interval) into a rate (speed).
    ///
    /// Scoped to the workout's OWN samples (`predicateForObjects(from:)`), not every
    /// sample in its time window: a second paired device recording the same run writes
    /// its own overlapping series, and a plain time-range query would sum both, so the
    /// durations exceed the real moving time and the normalized value collapses. Falls
    /// back to the time range for older/third-party workouts that don't associate their
    /// samples with the workout (else the scoped query is empty).
    private func quantityIntervalSeries(_ id: HKQuantityTypeIdentifier, unit: HKUnit,
                                        during scope: SampleScope) async throws -> [(start: Date, duration: TimeInterval, value: Double)] {
        if let objects = scope.objectPredicate {
            let scoped = try await intervalSeries(id, unit: unit, predicate: objects)
            if !scoped.isEmpty { return scoped }
        }
        return try await intervalSeries(id, unit: unit,
                                        predicate: HKQuery.predicateForSamples(withStart: scope.start, end: scope.end))
    }

    /// How far a run had come at both ends of every recorded stretch, s and m from its
    /// start. Only samples of the workout or its own source count: a phone in the pocket
    /// records the same metres a second time.
    private func distanceReadings(during scope: SampleScope) async throws -> [PaceCurve.Reading] {
        let own = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: scope.start, end: scope.end, options: .strictStartDate),
            HKQuery.predicateForObjects(from: scope.workout.sourceRevision.source),
        ])
        var series: [(start: Date, duration: TimeInterval, value: Double)] = []
        if let objects = scope.objectPredicate {
            series = try await intervalSeries(.distanceWalkingRunning, unit: .meter(), predicate: objects)
        }
        if series.isEmpty {
            series = try await intervalSeries(.distanceWalkingRunning, unit: .meter(), predicate: own)
        }
        var meters = 0.0
        return series.sorted { $0.start < $1.start }.flatMap { stretch -> [PaceCurve.Reading] in
            let start = stretch.start.timeIntervalSince(scope.start)
            defer { meters += stretch.value }
            return [(start, meters), (start + stretch.duration, meters + stretch.value)]
        }
    }

    private func intervalSeries(_ id: HKQuantityTypeIdentifier, unit: HKUnit,
                                predicate: NSPredicate) async throws -> [(start: Date, duration: TimeInterval, value: Double)] {
        let type = HKQuantityType(id)
        return try await withCheckedThrowingContinuation { continuation in
            let box = SeriesBox<(start: Date, duration: TimeInterval, value: Double)>()
            let query = HKQuantitySeriesSampleQuery(quantityType: type, predicate: predicate) {
                _, quantity, dateInterval, _, done, error in
                if let error {
                    if !box.didResume { box.didResume = true; continuation.resume(throwing: error) }
                    return
                }
                if let quantity, let dateInterval {
                    box.items.append((dateInterval.start, dateInterval.duration, quantity.doubleValue(for: unit)))
                }
                if done, !box.didResume {
                    box.didResume = true
                    continuation.resume(returning: box.items)
                }
            }
            store.execute(query)
        }
    }

    // MARK: - Garmin source filtering

    /// Garmin Connect mirrors every workout it records into Apple Health, so when
    /// Apple Health is the active source those sessions show up as duplicates of
    /// the ones the Garmin integration already provides. Drop anything authored by
    /// the Garmin Connect app on import. Matches by source name ("Connect") and by
    /// bundle identifier ("com.garmin.connect.mobile") to be robust to either.
    nonisolated private static func isGarmin(_ w: HKWorkout) -> Bool {
        let source = w.sourceRevision.source
        return source.bundleIdentifier.lowercased().contains("garmin")
            || source.name.caseInsensitiveCompare("Connect") == .orderedSame
    }

    // MARK: - Daily Health Metrics

    // MARK: - Heart Rate for Workout

    /// High-resolution HR stream for a workout, via `HKQuantitySeriesSampleQuery` —
    /// the same beat-to-beat series the CSV export and Apple Health show (≈ 1 s),
    /// not the ≈ 2.5 min aggregated samples a plain `HKSampleQuery` returns. Backs
    /// both the detail chart and the time-in-zone bucketing.
    func fetchHeartRateSeries(during scope: SampleScope) async throws -> [HeartRateSample] {
        let unit = HKUnit.count().unitDivided(by: HKUnit.minute())
        return try await quantitySeries(.heartRate, unit: unit, during: scope)
            .map { HeartRateSample(date: $0.date, bpm: $0.value) }
    }

    /// Enumerates the high-resolution data points stored *inside* each sample of a
    /// quantity series for the workout's interval (HR, power, …). Each point is
    /// timestamped at its interval start.
    private func quantitySeries(_ id: HKQuantityTypeIdentifier, unit: HKUnit,
                                during scope: SampleScope) async throws -> [(date: Date, value: Double)] {
        let type = HKQuantityType(id)
        let predicate = HKQuery.predicateForSamples(withStart: scope.start, end: scope.end)
        return try await withCheckedThrowingContinuation { continuation in
            let box = SeriesBox<(date: Date, value: Double)>()
            let query = HKQuantitySeriesSampleQuery(quantityType: type, predicate: predicate) {
                _, quantity, dateInterval, _, done, error in
                if let error {
                    if !box.didResume { box.didResume = true; continuation.resume(throwing: error) }
                    return
                }
                if let quantity, let dateInterval {
                    box.items.append((dateInterval.start, quantity.doubleValue(for: unit)))
                }
                if done, !box.didResume {
                    box.didResume = true
                    continuation.resume(returning: box.items)
                }
            }
            store.execute(query)
        }
    }

    /// Refetches a workout by its UUID string (as stored in `WorkoutSummary.id`).
    func fetchWorkout(id: String) async throws -> HKWorkout? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        let predicate = HKQuery.predicateForObject(with: uuid)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: .workoutType(),
                predicate: predicate,
                limit: 1,
                sortDescriptors: nil
            ) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: samples?.first as? HKWorkout)
            }
            store.execute(query)
        }
    }


    // MARK: - Performance metrics

    /// Fetch the latest performance values Apple Health exposes (FTP, VO2max).
    /// CSS is not available in HealthKit, so it is simply omitted.
    func fetchPerformanceMetrics() async throws -> [IngestedMetric] {
        var out: [IngestedMetric] = []
        let now = Date()
        if let ftp = try await fetchLatestQuantity(
            HKQuantityType(.cyclingFunctionalThresholdPower), unit: .watt()
        ), ftp > 0 {
            out.append(IngestedMetric(metricKey: "cycling_ftp", value: ftp, unit: "watts", source: "healthkit", date: now))
        }
        let vo2Unit = HKUnit.literUnit(with: .milli).unitDivided(by: .gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        if let vo2 = try await fetchLatestQuantity(HKQuantityType(.vo2Max), unit: vo2Unit), vo2 > 0 {
            out.append(IngestedMetric(metricKey: "vo2max_running", value: vo2, unit: "ml_kg_min", source: "healthkit", date: now))
        }
        if let weight = try await fetchLatestQuantity(HKQuantityType(.bodyMass), unit: .gramUnit(with: .kilo)), weight > 0 {
            out.append(IngestedMetric(metricKey: "weight_kg", value: weight, unit: "kg", source: "healthkit", date: now))
        }
        return out
    }

    // MARK: - Daily wellness (sleep / resting HR / HRV)

    /// Daily wellness time series Apple Health exposes — resting HR, overnight HRV
    /// (SDNN, ms) and sleep duration + stage breakdown. Mirrors the Garmin wellness
    /// ingest so `MetricKeys.wellness` is populated source-agnostically. Apple Health
    /// has no native sleep *score*, so `sleep_score` is omitted (only durations).
    func fetchWellnessMetrics(since: Date?) async throws -> [IngestedMetric] {
        let start = since ?? Calendar.current.date(byAdding: .day, value: -30, to: Calendar.current.startOfDay(for: Date()))!
        async let rhr = dailyAverage(HKQuantityType(.restingHeartRate),
                                     unit: HKUnit.count().unitDivided(by: .minute()),
                                     key: "resting_hr", unitToken: "bpm", since: start)
        async let hrv = dailyAverage(HKQuantityType(.heartRateVariabilitySDNN),
                                     unit: HKUnit.secondUnit(with: .milli),
                                     key: "hrv_overnight", unitToken: "ms", since: start)
        async let sleep = sleepMetrics(since: start)
        return try await rhr + hrv + sleep
    }

    /// Average of a quantity per calendar day (bucketed by each sample's end date),
    /// emitted as one `IngestedMetric` per day under `key`.
    private func dailyAverage(_ type: HKQuantityType, unit: HKUnit, key: String,
                             unitToken: String, since: Date) async throws -> [IngestedMetric] {
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil)
        let samples: [HKQuantitySample] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: type, predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: (samples as? [HKQuantitySample]) ?? [])
            }
            store.execute(query)
        }
        let cal = Calendar.current
        var sums: [Date: (total: Double, n: Int)] = [:]
        for s in samples {
            let day = cal.startOfDay(for: s.endDate)
            let v = s.quantity.doubleValue(for: unit)
            let cur = sums[day] ?? (0, 0)
            sums[day] = (cur.total + v, cur.n + 1)
        }
        return sums.map { day, agg in
            IngestedMetric(metricKey: key, value: agg.total / Double(agg.n), unit: unitToken, source: "healthkit", date: day)
        }
    }

    /// Per-night sleep duration + stage breakdown (hours), bucketed by wake day.
    private func sleepMetrics(since: Date) async throws -> [IngestedMetric] {
        let predicate = HKQuery.predicateForSamples(withStart: since, end: nil)
        let samples: [HKCategorySample] = try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(sampleType: HKCategoryType(.sleepAnalysis), predicate: predicate,
                                      limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                continuation.resume(returning: (samples as? [HKCategorySample]) ?? [])
            }
            store.execute(query)
        }
        let cal = Calendar.current
        // day → (deep, rem, light, awake) seconds
        var nights: [Date: (deep: Double, rem: Double, light: Double, awake: Double)] = [:]
        for s in samples {
            let day = cal.startOfDay(for: s.endDate)  // attribute the night to the wake day
            let dur = s.endDate.timeIntervalSince(s.startDate)
            var n = nights[day] ?? (0, 0, 0, 0)
            switch s.value {
            case HKCategoryValueSleepAnalysis.asleepDeep.rawValue: n.deep += dur
            case HKCategoryValueSleepAnalysis.asleepREM.rawValue: n.rem += dur
            case HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                 HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue: n.light += dur
            case HKCategoryValueSleepAnalysis.awake.rawValue: n.awake += dur
            default: break  // inBed overlaps the stages — ignore to avoid double-counting
            }
            nights[day] = n
        }
        var out: [IngestedMetric] = []
        for (day, n) in nights {
            let asleep = n.deep + n.rem + n.light
            guard asleep > 0 else { continue }
            func h(_ s: Double) -> Double { s / 3600 }
            out.append(IngestedMetric(metricKey: "sleep_duration_h", value: h(asleep), unit: "h", source: "healthkit", date: day))
            out.append(IngestedMetric(metricKey: "sleep_deep_h", value: h(n.deep), unit: "h", source: "healthkit", date: day))
            out.append(IngestedMetric(metricKey: "sleep_rem_h", value: h(n.rem), unit: "h", source: "healthkit", date: day))
            out.append(IngestedMetric(metricKey: "sleep_light_h", value: h(n.light), unit: "h", source: "healthkit", date: day))
            out.append(IngestedMetric(metricKey: "sleep_awake_h", value: h(n.awake), unit: "h", source: "healthkit", date: day))
        }
        return out
    }

    /// Most recent sample for `type`, in `unit`, or nil if none.
    private func fetchLatestQuantity(_ type: HKQuantityType, unit: HKUnit) async throws -> Double? {
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        return try await withCheckedThrowingContinuation { continuation in
            let query = HKSampleQuery(
                sampleType: type, predicate: nil, limit: 1, sortDescriptors: [sort]
            ) { _, samples, error in
                if let error { continuation.resume(throwing: error); return }
                let value = (samples?.first as? HKQuantitySample)?.quantity.doubleValue(for: unit)
                continuation.resume(returning: value)
            }
            store.execute(query)
        }
    }

    // MARK: - Formatting helpers

    /// Local wall-clock `HH:mm` of the workout start — parsed back into `startMinute`
    /// by the store (`clockMinute(fromDetails:)`), mirroring Garmin's `time` field —
    /// and of its end (`end_time`).
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()


    private static func sportName(for type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "Running"
        case .cycling: return "Cycling"
        case .swimming: return "Swimming"
        case .walking: return "Walking"
        case .hiking: return "Hiking"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength"
        // Multisport: the parent session and the legs in between. Matches Garmin's
        // `multi_sport` / `transition` sport keys so both sources agree.
        case .swimBikeRun: return "multi_sport"
        case .transition: return "transition"
        default: return "Workout"
        }
    }

}

// MARK: - Data Models

struct HeartRateSample: Identifiable {
    let id = UUID()
    let date: Date
    let bpm: Double
}

// MARK: - Errors

enum HKServiceError: LocalizedError {
    case notAvailable

    var errorDescription: String? {
        "HealthKit is not available on this device."
    }
}
