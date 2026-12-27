import Foundation
import SwiftData

extension TrainingDataStore {
    // MARK: - Performance metrics

    /// Upsert a batch of performance metrics. Same (metric, source, day) updates
    /// in place; a new day appends, building the time series.
    func ingestMetrics(_ metrics: [IngestedMetric]) {
        guard !metrics.isEmpty else { return }
        let cal = Calendar.current
        for m in metrics {
            let day = cal.startOfDay(for: m.date)
            let id = "\(m.metricKey):\(m.source):\(DateFormatter.ymd.string(from: day))"
            let existing = try? context.fetch(
                FetchDescriptor<PerformanceMetricRecord>(predicate: #Predicate { $0.id == id })
            ).first
            if let record = existing {
                record.set(\.metricKey, m.metricKey)
                record.set(\.value, m.value)
                record.set(\.unit, m.unit)
                record.set(\.source, m.source)
                record.set(\.date, day)
            } else {
                context.insert(PerformanceMetricRecord(
                    id: id, metricKey: m.metricKey, value: m.value, unit: m.unit, source: m.source, date: day
                ))
            }
        }
        guard context.hasChanges else { return }
        dedupe(PerformanceMetricRecord.self) { $0.id }
        try? context.save()
        markChanged()
    }

    /// Source preference when two records share the newest day for a metric. A
    /// hand-entered value outranks a synced one — the athlete's correction wins on
    /// its day (see `setManualMetric`).
    private static func sourceRank(_ source: String) -> Int {
        switch source {
        case "manual": return PerformanceHistory.manualRank
        case "garmin": return 2
        default: return 1   // "healthkit"
        }
    }

    /// The full performance-metric history as a point-in-time–queryable resolver, built
    /// once and kept until the rows or settings it reads change (`Resolved`).
    /// `adding` contributes HR evidence the store doesn't hold yet — the activities of
    /// an ingest pass in flight (see `ingest`); it never enters the cache.
    /// `workouts` is every stored row, from a caller that already fetched them.
    func performanceHistory(adding incoming: [PerformanceHistory.ActivityEvidence] = [],
                            workouts: [WorkoutRecord]? = nil) -> PerformanceHistory {
        let settings = resolvedUnder()
        if incoming.isEmpty, !inputsStale, let resolved, resolved.settings == settings {
            return resolved.history
        }
        let perf = Perf.begin("performanceHistory"); defer { Perf.end(perf) }
        let cyclingEstimate = settings.vo2max || settings.ftp || settings.cp
        let wantsSessions = cyclingEstimate || settings.ltPace || settings.runVO2
        let wantsEvidence = wantsSessions || settings.lthr || settings.bikeLTHR

        // Order-independent, so two fetches of the same rows agree.
        var fingerprint = 0
        func mix(_ values: any Hashable...) {
            var hasher = Hasher()
            for value in values { value.hash(into: &hasher) }
            fingerprint &+= hasher.finalize()
        }
        let keys = PerformanceHistory.readKeys
        let records = (try? context.fetch(FetchDescriptor<PerformanceMetricRecord>(
            predicate: #Predicate { keys.contains($0.metricKey) }))) ?? []
        for r in records { mix(r.metricKey, r.date, r.value, r.source) }
        // One pass for evidence and session dates, only when an estimate that reads them is
        // switched on: `WorkoutRecord` has no partial fault here, so a fetch materializes
        // every stored stream blob.
        var rows: [WorkoutRecord] = [], sessions: [Date] = []
        if wantsEvidence {
            let completed = (workouts ?? (try? context.fetch(FetchDescriptor<WorkoutRecord>(
                predicate: #Predicate { $0.isCompleted }))) ?? []).filter(\.isCompleted)
            rows = completed.filter {
                $0.steadyHR20 > 0 || $0.paceHRProfileJSON != ""
                    || $0.submaxProfileJSON != "" || $0.wPrimeFloorsJSON != ""
            }
            for r in rows {
                mix(r.id, r.date, r.steadyHR20, r.peakHR, r.paceHRProfileJSON, r.submaxProfileJSON,
                    r.wPrimeFloorsJSON, r.sport)
            }
            // Detraining counts idle days from the last session of *any* sport, for both filters.
            if wantsSessions {
                sessions = completed.map(\.date)
                for date in sessions { mix(date) }
            }
        }
        if incoming.isEmpty, let resolved, resolved.settings == settings, resolved.fingerprint == fingerprint {
            inputsStale = false
            return resolved.history
        }

        var byKey: [String: [PerformanceHistory.Entry]] = [:]
        for r in records {
            byKey[r.metricKey, default: []].append(
                .init(date: r.date, value: r.value, rank: Self.sourceRank(r.source))
            )
        }
        var observations = rows.map {
            PerformanceHistory.ActivityEvidence(
                id: $0.id, date: $0.date, steadyHR20: $0.steadyHR20, peakHR: $0.peakHR,
                paceProfile: LTPaceEstimate.decode($0.paceHRProfileJSON),
                submaxProfile: VO2maxEstimate.decode($0.submaxProfileJSON),
                wPrimeFloors: CriticalPowerEstimate.decode($0.wPrimeFloorsJSON),
                family: SportFamily(sportKey: $0.sport))
        }
        if wantsEvidence {
            observations += incoming.filter {
                $0.steadyHR20 > 0 || !$0.paceProfile.isEmpty || !$0.submaxProfile.isEmpty
                    || !$0.wPrimeFloors.isEmpty
            }
        }
        if wantsSessions { sessions += incoming.map(\.date) }
        let history = PerformanceHistory(
            byKey: byKey,
            estimateFTPFromCP: settings.ftp,
            estimateVO2maxFromRides: settings.vo2max,
            estimateCPFromRides: settings.cp,
            estimateLTHRFromHRMax: settings.lthr,
            estimateLTPaceFromRuns: settings.ltPace,
            estimateRunningVO2maxFromRuns: settings.runVO2,
            estimateCyclingLTHRFromRides: settings.bikeLTHR,
            ltPaceFractionOverride: settings.fraction,
            hrZones: settings.hrZones,
            evidence: observations,
            sessionDates: sessions)
        if incoming.isEmpty {
            resolved = Resolved(settings: settings, fingerprint: fingerprint, history: history)
            inputsStale = false
        }
        return history
    }

    /// Re-score every completed activity in place against the current thresholds —
    /// the hook for a threshold opt-in that moves every past date. Time in zone is
    /// re-bucketed from each row's stored `ZoneHistogram`, so the result matches a
    /// full re-ingest exactly; a row stored before histograms existed keeps the zones
    /// it was ingested with until it is fetched again. Each ride's
    /// W′ floors are re-derived from its stored stream first (off the main actor — the
    /// one expensive part), since the CP they prove is what the load is scored against.
    /// Reports `(done, total)` as it goes and yields periodically so the caller can
    /// render it; the models themselves stay on the main actor, fetched anew after every
    /// pause: a delete or an iCloud merge may have taken a row meanwhile.
    @discardableResult
    func rescoreAllActivities(progress: (Int, Int) -> Void = { _, _ in }) async -> Int {
        let rows = activities(since: nil)
        let ids = rows.map(\.id)
        let rides = rows.filter { !$0.streamsData.isEmpty && SportFamily(sportKey: $0.sport) == .bike }.map(\.id)
        let total = rides.count + ids.count
        for (i, id) in rides.enumerated() {
            guard let r = activity(id: id) else { continue }
            let (sport, segments, streams) = (r.sport, r.segmentsJSON, r.streamsData)
            let floors = await Task.detached {
                Self.wPrimeFloors(sport: sport, segmentsJSON: segments, streamsData: streams)
            }.value
            activity(id: id)?.wPrimeFloorsJSON = CriticalPowerEstimate.encode(floors)
            progress(i + 1, total)
        }
        inputsStale = true
        let history = performanceHistory()
        await inSlices(ids) { row, done in
            Self.rescore(row, history: history)
            progress(rides.count + done, total)
        }
        try? context.save()
        UserDefaults.standard.set(false, forKey: Self.historyNeedsRescoreKey)
        markChanged()
        return ids.count
    }

    /// Put the heart-rate time in zone of every completed workout on the chosen zone model,
    /// from the stored histograms. No load is scored: it doesn't read the model. A choice
    /// made while this runs supersedes it.
    func rebucketHeartRateZones() async {
        let model = HRZones.current
        let history = performanceHistory()
        await inSlices(activities(since: nil).map(\.id), while: { HRZones.current == model }) { row, _ in
            Self.rebucketHeartRate(row, history: history)
        }
        guard HRZones.current == model else { return }
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    /// Runs `body` over the completed rows `ids` with the number done, a slice at a time:
    /// the main actor is free in between, so each slice fetches its rows itself.
    private func inSlices(_ ids: [String], while goesOn: () -> Bool = { true }, _ body: (WorkoutRecord, Int) -> Void) async {
        for start in stride(from: 0, to: ids.count, by: 25) where goesOn() {
            let slice = Array(ids[start..<min(start + 25, ids.count)])
            let rows = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
                predicate: #Predicate { slice.contains($0.id) && $0.isCompleted }))) ?? []
            for (i, row) in rows.enumerated() { body(row, start + i + 1) }
            await Task.yield()
        }
    }

    /// Writes only what changed: every write is exported to iCloud.
    private static func rebucketHeartRate(_ r: WorkoutRecord, history: PerformanceHistory) {
        let snapshot = history.snapshot(asOf: r.date, resolving: ["lactate_threshold_hr", "lactate_threshold_hr_cycling"])
        func apply(_ histogram: Data, to details: inout [String: Any]) -> Bool {
            guard let samples = ZoneHistogram.decode(histogram)?[.heartRate] else { return false }
            func zones(_ d: [String: Any]) -> [[Double]?] {
                [ZoneDistribution.zoneSeconds(details: d, metric: .heartRate),
                 ZoneDistribution.zoneBounds(details: d, metric: .heartRate)]
            }
            let before = zones(details)
            ZoneBucketing.apply([.heartRate: samples], to: &details, snapshot: snapshot)
            return zones(details) != before
        }
        if !r.segmentsJSON.isEmpty {
            var segments = WorkoutSegments.decode(r.segmentsJSON)
            var changed = false
            for i in segments.indices where apply(segments[i].zoneHistogramData, to: &segments[i].details) { changed = true }
            if changed { r.segmentsJSON = WorkoutSegments.encode(segments) }
        } else if var details = r.detailsJSON.jsonObject, apply(r.zoneHistogramData, to: &details) {
            r.detailsJSON = jsonString(details) ?? r.detailsJSON
        }
    }

    /// Re-score one stored row in place, no refetch. The athlete's other edits are already
    /// materialized into the details; their TSS goes on top (`applyManualTSS`).
    static func rescore(_ r: WorkoutRecord, history: PerformanceHistory) {
        let snapshot = history.snapshot(asOf: r.date, resolving: PerformanceHistory.scoringKeys(
            sport: r.sport, multisport: !r.segmentsJSON.isEmpty))
        if !r.segmentsJSON.isEmpty {
            var segments = WorkoutSegments.decode(r.segmentsJSON)
            let (km, tss, basis) = TSSScoring.scoreSegments(
                &segments, snapshot: snapshot, zoneSamples: TSSScoring.legZoneSamples(segments))
            r.segmentsJSON = WorkoutSegments.encode(segments)
            (r.distanceKm, r.tss, r.tssBasis) = (km, tss, basis)
        } else if var details = r.detailsJSON.jsonObject {
            let (km, tss, basis) = TSSScoring.score(
                &details, snapshot: snapshot,
                zoneSamples: ZoneHistogram.decode(r.zoneHistogramData) ?? [:])
            (r.distanceKm, r.tss, r.tssBasis) = (km, tss, basis)
            r.detailsJSON = jsonString(details) ?? r.detailsJSON
        }
        applyManualTSS(r)
    }

    /// What a resolution was resolved under: the calculation opt-ins and the LT-pace
    /// fraction, which move every threshold without a row being written.
    struct Key: Equatable {
        let ftp, cp, vo2max, lthr, ltPace, runVO2, bikeLTHR: Bool
        let fraction: Double?
        let hrZones: HRZones
    }

    /// The resolver and everything resolved from it, valid for exactly one state of its
    /// inputs: the settings (`Key`) and the rows it reads (`fingerprint`). A store write
    /// only marks the rows unverified (`inputsStale`); the next read re-fetches them and
    /// keeps all of this when they turn out unchanged — most writes (a planned workout,
    /// an ATP edit, a sync that brought nothing new) touch none of them.
    struct Resolved {
        let settings: Key
        let fingerprint: Int
        let history: PerformanceHistory
        var latest: PerformanceSnapshot?
        /// Estimated series per family. CP, W′ and FTP cost a posterior per date, so every
        /// screen asking for one shares one computation of all three
        /// (`PerformanceHistory.seriesFamily`).
        var series: [String: Task<[String: [MetricPoint]], Never>] = [:]
        /// The workouts that moved each estimate, per family like `series` but resolved
        /// only once a marker's page asks.
        var moves: [String: Task<[String: [MarkerMove]], Never>] = [:]
    }

    /// Latest value per metric key — the source for the coach's prompt context,
    /// the Settings display, and the planned-workout estimators, which read it per list row.
    func latestSnapshot() -> PerformanceSnapshot {
        let history = performanceHistory()
        if let snap = resolved?.latest { return snap }
        let snap = history.snapshot(asOf: .distantFuture)
        resolved?.latest = snap
        return snap
    }

    func resolvedUnder() -> Key {
        func on(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
        return Key(ftp: on(AppSettings.estimateFTPFromCPKey), cp: on(AppSettings.estimateCPFromRidesKey),
                   vo2max: on(AppSettings.estimateVO2maxFromRidesKey),
                   lthr: on(AppSettings.estimateLTHRFromHRMaxKey),
                   ltPace: on(AppSettings.estimateLTPaceFromRunsKey),
                   runVO2: on(AppSettings.estimateRunningVO2maxFromRunsKey),
                   bikeLTHR: on(AppSettings.estimateCyclingLTHRFromRidesKey),
                   fraction: AppSettings.storedLTPaceFraction, hrZones: .current)
    }

    private func seriesTask(_ key: String) -> Task<[String: [MetricPoint]], Never> {
        let history = performanceHistory()
        let family = PerformanceHistory.seriesFamily(of: key)
        if let task = resolved?.series[family[0]] { return task }
        let task = Task.detached(priority: .utility) {
            let perf = Perf.begin("estimatedSeries", family[0]); defer { Perf.end(perf) }
            return history.estimatedSeries(family)
        }
        resolved?.series[family[0]] = task
        return task
    }

    /// Every workout that moved an estimated marker (`PerformanceHistory.moves`), resolved
    /// off the main actor and cached. Empty for a marker that holds readings.
    func markerMoves(_ key: String) async -> [MarkerMove] {
        guard PerformanceHistory.estimatedKeys.contains(key) else { return [] }
        let history = performanceHistory()
        let family = PerformanceHistory.seriesFamily(of: key)
        let task = resolved?.moves[family[0]] ?? Task.detached(priority: .userInitiated) { history.moves(family) }
        resolved?.moves[family[0]] = task
        return await task.value[key] ?? []
    }

    /// What one workout did to every estimated marker, by key.
    func markerMoves(ofActivity id: String) async -> [String: MarkerMove] {
        let history = performanceHistory()
        return await Task.detached(priority: .utility) {
            history.moves(PerformanceHistory.estimatedKeys, of: id).compactMapValues(\.first)
        }.value
    }

    /// Start the expensive series before anyone opens them.
    func prewarmSeries() {
        let settings = resolvedUnder()
        guard settings.cp || settings.ftp else { return }
        _ = seriesTask(PerformanceHistory.cpPosteriorKeys[0])
    }

    /// Start resolving a marker's series; a stored one has nothing to resolve.
    func prewarmSeries(_ key: String) {
        guard PerformanceHistory.estimatedKeys.contains(key) else { return }
        _ = seriesTask(key)
    }

    /// Ascending day-by-day history for one metric key — the progression the
    /// Statistics charts plot. A threshold the athlete estimates has no stored series
    /// to read: it resolves per date, so it is re-derived (and flagged) instead.
    func metricHistory(_ key: String) -> [MetricPoint] {
        if PerformanceHistory.estimatedKeys.contains(key) {
            let estimated = performanceHistory().estimatedSeries(key)
            if !estimated.isEmpty { return estimated }
        }
        return storedHistory(key)
    }

    /// The value an estimated key holds now — its series' final point without the series,
    /// nil for a key that reads its stored series.
    func currentEstimate(_ key: String) -> MetricPoint? {
        performanceHistory().estimatedSeries([key], latestOnly: true)[key]?.last
    }

    /// `metricHistory` with the re-resolution off the main actor and cached
    /// (`seriesTasks`). The store fetch has to stay here — the models are `@MainActor` —
    /// but `PerformanceHistory` is a `Sendable` value, and for an estimated key the
    /// per-date re-resolution is all of the cost.
    func metricHistory(_ key: String) async -> [MetricPoint] {
        if PerformanceHistory.estimatedKeys.contains(key),
           let estimated = await seriesTask(key).value[key], !estimated.isEmpty {
            return estimated
        }
        return storedHistory(key)
    }

    /// A key's stored readings, one a day, ascending; `since` is not for a manual-first key.
    func storedHistory(_ key: String, since: Date = .distantPast) -> [MetricPoint] {
        let records = (try? context.fetch(
            FetchDescriptor<PerformanceMetricRecord>(
                predicate: #Predicate { $0.metricKey == key && $0.date >= since },
                sortBy: [SortDescriptor(\.date, order: .forward)]
            )
        )) ?? []
        // From the first hand-entered reading on, a manual-first metric shows only the
        // athlete's own readings — the ones the resolver uses.
        let firstManual = PerformanceHistory.manualFirstKeys.contains(key)
            ? records.first { $0.source == "manual" }?.date : nil
        var perDay: [Date: PerformanceMetricRecord] = [:]
        for r in records where firstManual.map({ r.source == "manual" || r.date < $0 }) ?? true {
            if let cur = perDay[r.date] {
                if Self.sourceRank(r.source) > Self.sourceRank(cur.source) { perDay[r.date] = r }
            } else {
                perDay[r.date] = r
            }
        }
        return perDay.values
            .map { MetricPoint(date: $0.date, value: $0.value) }
            .sorted { $0.date < $1.date }
    }

    // MARK: - Manual entry

    /// Write a hand-entered performance value at `date` (start-of-day). Upserts the
    /// `source: "manual"` record for that key+day, so a re-entry edits in place.
    func setManualMetric(key: String, value: Double, unit: String, date: Date) {
        ingestMetrics([IngestedMetric(metricKey: key, value: value, unit: unit, source: "manual", date: date)])
    }

    /// Remove the manual value for a key on a given day.
    func deleteManualMetric(key: String, date: Date) {
        let day = Calendar.current.startOfDay(for: date)
        let id = "\(key):manual:\(DateFormatter.ymd.string(from: day))"
        guard let record = try? context.fetch(
            FetchDescriptor<PerformanceMetricRecord>(predicate: #Predicate { $0.id == id })
        ).first else { return }
        context.delete(record)
        try? context.save()
        markChanged()
    }

    /// Ascending manual-only points for a key — the athlete's editable entries.
    /// The date a one-time seed of an athlete constant belongs on: the earliest
    /// activity on record, so every stored workout is covered by it. `nil` when the
    /// key already has a reading — the seed is a cold start, never a correction.
    ///
    /// Dating it at "now" instead would leave every past date without the value, and
    /// `snapshot(asOf:)` resolves each threshold against the reading in force on the
    /// activity's own date — a fresh install would draw no history at all.
    func seedDate(for key: String) -> Date? {
        var readings = FetchDescriptor<PerformanceMetricRecord>(
            predicate: #Predicate { $0.metricKey == key })
        readings.fetchLimit = 1
        guard ((try? context.fetch(readings))?.isEmpty ?? true) else { return nil }
        var first = FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isCompleted },
            sortBy: [SortDescriptor(\.date, order: .forward)])
        first.fetchLimit = 1
        return (try? context.fetch(first))?.first?.date ?? Date()
    }

    func manualMetricEntries(key: String) -> [MetricPoint] {
        let records = (try? context.fetch(
            FetchDescriptor<PerformanceMetricRecord>(
                predicate: #Predicate { $0.metricKey == key && $0.source == "manual" },
                sortBy: [SortDescriptor(\.date, order: .forward)]
            )
        )) ?? []
        return records.map { MetricPoint(date: $0.date, value: $0.value) }
    }
}
