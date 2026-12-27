import Foundation
import HealthKit

// MARK: - Data Sync Coordinator
//
// GOAL.md step 2: actively synchronize the latest activities from the active
// data source (Garmin / Apple Health) into the local database on launch, then
// serve the coach's `get_workouts` exclusively from that local database.
//
// The coach never reads activities live anymore — it reads what the launch sync
// (and subsequent syncs) persisted. This keeps conversations fast and offline-
// resilient, and guarantees the PMC engine and the coach see the same history.

/// Reports `(done, total)` from a source's per-activity fetch loop. `@Sendable` and
/// async because the loops run outside the main actor, in the sources.
typealias SyncProgressHandler = @Sendable (Int, Int) async -> Void

@Observable
@MainActor
final class DataSyncCoordinator {
    static let shared = DataSyncCoordinator()

    init(store: TrainingDataStore = .shared, makeTarget: @escaping @MainActor (WriteTarget) -> WorkoutSyncTarget = WorkoutTargetFactory.make) {
        self.store = store
        self.makeTarget = makeTarget
    }

    private let store: TrainingDataStore
    private let makeTarget: @MainActor (WriteTarget) -> WorkoutSyncTarget

    /// Progress of the running sync, nil when idle; `total` stays 0 until its
    /// activity loop starts. Only that loop is counted: it is the part that costs one
    /// network round-trip per workout, while the metric range calls are a handful of
    /// requests that finish before any total is known.
    struct SyncProgress: Equatable {
        var source: DataSource
        var done: Int
        var total: Int
    }
    private(set) var progress: SyncProgress?

    /// The handler handed to a source, plus the guarantee that the bar clears however
    /// the sync ends. Nested syncs would fight over one bar, so the inner one reports
    /// nothing rather than resetting the outer's total.
    private func withProgress<T>(_ source: DataSource,
                                 _ body: (SyncProgressHandler?) async throws -> T) async rethrows -> T {
        guard progress == nil else { return try await body(nil) }
        progress = SyncProgress(source: source, done: 0, total: 0)
        defer { progress = nil }
        return try await body { @Sendable @MainActor done, total in
            self.progress = SyncProgress(source: source, done: done, total: total)
        }
    }

    /// How many recent workouts an Apple Health sync reads.
    private let syncCount = 100
    private static let lookbackDays = 7

    // MARK: - Sync state (last successful sync per source)

    private func lastSyncKey(_ source: DataSource) -> String {
        "trigenius.lastSync.\(source.rawValue)"
    }

    /// When `source` was last synced, or nil if never.
    func lastSync(for source: DataSource) -> Date? {
        let t = UserDefaults.standard.double(forKey: lastSyncKey(source))
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// Whether every source was read after the last full week ended, so that it is complete.
    func isLastWeekSynced(_ sources: Set<DataSource>) -> Bool {
        let thisWeek = TrainingVolume.weekStart(of: .now)
        return !sources.isEmpty && sources.allSatisfy { lastSync(for: $0).map { $0 >= thisWeek } ?? false }
    }

    private func markSynced(_ source: DataSource, at date: Date = Date()) {
        let isFirstThisWeek = lastSync(for: source).map { $0 < TrainingVolume.weekStart(of: date) } ?? true
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: lastSyncKey(source))
        // The dashboard counts the last week only from here on, and a sync that brought
        // nothing new has not made it reload.
        if isFirstThisWeek { store.markChanged(thresholdInputs: false) }
    }

    /// A first sync brings in training of the past weeks along with the rest, and what it
    /// does to a marker is no milestone. Called once the source is known to answer, or one
    /// that never syncs would keep the baselines from ever standing.
    private func prepareBackfill(_ source: DataSource) {
        if lastSync(for: source) == nil { MarkerMilestoneStore.shared.forgetBaselines() }
    }

    /// Forget the last-sync watermark for every source so the next sync reaches back
    /// its full history. Pairs with wiping the local database.
    func resetSyncState() {
        for source in DataSource.allCases {
            UserDefaults.standard.removeObject(forKey: lastSyncKey(source))
        }
    }

    /// Re-read every Apple Health workout fresh, recomputing each in place (`ingest`
    /// upserts by id, overwriting `detailsJSON` + TSS). Returns the activity count,
    /// or nil on failure. Garmin needs no counterpart: its sync re-fetches every row
    /// below `GarminService.ingestVersion` on its own.
    @discardableResult
    func resyncAppleHealth() async -> Int? {
        UserDefaults.standard.removeObject(forKey: lastSyncKey(.appleHealth))
        return await sync(source: .appleHealth)
    }

    /// Remove everything Garmin synced (`TrainingDataStore.deleteSourceData`) and
    /// forget its watermark, so the next sync reaches back the full `GarminHistory`.
    func deleteGarminData() {
        store.deleteSourceData("garmin")
        UserDefaults.standard.removeObject(forKey: lastSyncKey(.garmin))
    }

    // MARK: - Sync

    /// Pull activities from `source` into the local database. Incremental: only
    /// fetches the `windowDays` before today; the first ever sync reaches back the
    /// full history. Ingest upserts by id, so re-fetching days already synced is
    /// harmless.
    /// Returns the number of activities now stored, or nil on failure.
    @discardableResult
    func sync(source: DataSource) async -> Int? {
        let perf = Perf.begin("sync", source.rawValue); defer { Perf.end(perf) }
        // Number of days back to fetch. nil = full backfill (first sync).
        let days = windowDays(since: lastSync(for: source))
        let erasures = store.erasures

        switch source {
        case .garmin:
            let cal = Calendar.current
            let from = days.flatMap { cal.date(byAdding: .day, value: -$0, to: cal.startOfDay(for: Date())) }
            return await syncGarmin(from: from ?? GarminHistory.stored.start)
        case .appleHealth:
            do {
                try await HealthKitService.shared.requestAuthorization()
                prepareBackfill(source)
                let since = days.map { Calendar.current.date(byAdding: .day, value: -$0, to: Calendar.current.startOfDay(for: Date()))! }
                let stored = store.completedOnlyIds(source: "healthkit", from: since ?? .distantPast)
                // On a full backfill, fetch generously so the reconcile below has
                // the complete keep-set and doesn't drop legitimate older records.
                let count = since == nil ? max(syncCount, 1000) : syncCount
                // Ingest performance + wellness metrics before activities so the store
                // scores each activity's TSS against the thresholds current on its date.
                // Only when Apple Health is the chosen metrics source — otherwise the
                // metrics come from the other provider (avoids double-sourcing FTP,
                // sleep, etc.).
                let metricsFromHere = AppSettings.storedMetricsSource() == .appleHealth
                if metricsFromHere {
                    let metrics = (try? await HealthKitService.shared.fetchPerformanceMetrics()) ?? []
                    store.ingestMetrics(metrics)
                }
                // Build the rich per-workout record (HR/power/pace + the raw zone
                // streams); the store buckets and scores it against each workout's own
                // thresholds at ingest.
                let dtos = try await withProgress(.appleHealth) {
                    try await HealthKitService.shared.fetchActivities(count: count, since: since, progress: $0)
                }
                await store.ingest(dtos, unlessErasedSince: erasures)
                guard store.erasures == erasures else { return nil }
                // Reconcile: remove HealthKit records no longer returned within the
                // synced window — deleted there, or authored by Garmin Connect. Only what
                // was stored before the read: an overlapping sync may have added newer ones.
                store.deleteCompletedOnly(ids: stored.subtracting(dtos.map(\.id)))
                // Apple Health daily wellness (sleep / resting HR / HRV) → the same
                // `MetricKeys.wellness` series the Garmin path populates.
                if metricsFromHere {
                    let wellnessSince = since ?? Calendar.current.date(byAdding: .day, value: -30, to: Calendar.current.startOfDay(for: Date()))
                    let wellness = (try? await HealthKitService.shared.fetchWellnessMetrics(since: wellnessSince)) ?? []
                    store.ingestMetrics(wellness)
                }
                markSynced(source)
                return store.count
            } catch {
                return nil
            }
        }
    }

    /// Sync every enabled read source in turn (parallel read). Each source keeps its
    /// own watermark, so they advance independently. Garmin is skipped silently when
    /// not authenticated. Returns `false` if any source failed, so a manual refresh
    /// can surface that instead of silently looking like "nothing new".
    @discardableResult
    func syncAll(_ sources: Set<DataSource>) async -> Bool {
        let perf = Perf.begin("syncAll"); defer { Perf.end(perf) }
        // Sync the chosen metrics source first so the FTP/threshold series is present
        // before the *other* source's activities are scored at ingest (ingest order is
        // load-bearing — TSS is scored against the thresholds current on each date).
        let metricsSource = AppSettings.storedMetricsSource()
        let ordered = sources.sorted { a, b in
            if a == metricsSource { return true }
            if b == metricsSource { return false }
            return a.rawValue < b.rawValue
        }
        var allSucceeded = true
        for source in ordered {
            if await sync(source: source) == nil { allSucceeded = false }
        }
        store.syncRaceSlots()
        store.keepFinishedWeeks()
        return allSucceeded
    }

    // MARK: - Garmin sync

    /// Bring Garmin up to date from `from` to today: the metric history first, then
    /// every activity the store lacks or holds below `GarminService.ingestVersion` —
    /// reaching further back when an outdated row is older than `from`. The
    /// incremental sync, the history import and an ignored workout's restore all run
    /// through here. Returns the stored activity count, or nil on failure.
    @discardableResult
    func syncGarmin(from: Date) async -> Int? {
        guard await GarminAuth.shared.isAuthenticated else { return nil }
        prepareBackfill(.garmin)
        let erasures = store.erasures
        let today = Date()
        let outdated = store.oldestOutdatedActivity(source: "garmin", version: GarminService.ingestVersion)
        let start = min(Calendar.current.startOfDay(for: from), outdated ?? .distantFuture)
        return await withProgress(.garmin) { progress in
            // Metrics FIRST: activity TSS is scored by the store at ingest against the
            // thresholds current on each activity's own date (`snapshot(asOf:)`), so
            // the FTP/CSS/threshold series must already be present when the
            // activities land. Only when Garmin is the chosen metrics source —
            // otherwise they come from the other provider.
            if AppSettings.storedMetricsSource() == .garmin {
                let m = Perf.begin("garmin.metrics")
                await syncGarminMetrics(from: start, to: today)
                Perf.end(m)
            }
            let ap = Perf.begin("garmin.activities")
            let fetched = await GarminService.shared.syncActivities(
                startDate: DateFormatter.ymd.string(from: start),
                endDate: DateFormatter.ymd.string(from: today),
                progress: progress)
            Perf.end(ap)
            // Only advance the watermark on success, else a network failure (or "Delete all
            // my data" meanwhile) would skip the window on the next (now smaller) incremental sync.
            guard fetched != nil, store.erasures == erasures else { return nil }
            // Mirror planned calendar workouts into the local scheduled store so
            // the dashboard Agenda, calendar screen and weekly targets reflect them.
            let sp = Perf.begin("garmin.scheduled")
            await syncScheduledWorkouts(source: .garmin)
            Perf.end(sp)
            markSynced(.garmin)
            return store.count
        }
    }

    /// Re-fetch one completed activity fresh from its source and re-ingest it
    /// (upserts in place, refreshing a folded plan's actuals too) — the detail
    /// view's debug refetch. `id` is the stored completed id (`garmin:…` /
    /// `healthkit:…`); Garmin re-pulls the activity's whole day force-refreshed.
    @discardableResult
    func refetchActivity(id: String, date: Date) async -> Bool {
        if id.hasPrefix("garmin:") {
            guard await GarminAuth.shared.isAuthenticated else { return false }
            let day = DateFormatter.ymd.string(from: date)
            return await GarminService.shared.syncActivities(startDate: day, endDate: day, force: true) != nil
        }
        if id.hasPrefix("healthkit:") {
            guard let uuid = UUID(uuidString: TrainingDataStore.rawId(id)),
                  let dto = try? await HealthKitService.shared.fetchActivity(uuid: uuid)
            else { return false }
            await store.ingest([dto])
            return true
        }
        return false
    }

    // MARK: - Garmin metric-history sync (wellness + performance + zones)

    /// Pull the wellness (sleep/rHR/HRV) + historical performance (FTP, VO2max,
    /// thresholds, CSS, weight) time series and the training zones for `[from, to]`
    /// into the DB. Best-effort and idempotent (upsert by metric+source+day, so
    /// re-syncing a window only updates — "written only if not already present").
    /// Returns the `syncUserSettings` summary line for the `sync_user_settings` tool.
    @discardableResult
    private func syncGarminMetrics(from: Date, to: Date) async -> String {
        let start = DateFormatter.ymd.string(from: from)
        let end = DateFormatter.ymd.string(from: to)
        // The metric-history pull and the training-zones fetch are independent network
        // work (syncUserSettings reads no store state) — run them concurrently, then
        // write both. Order of the two ingests is irrelevant (disjoint metric keys).
        async let historyTask = GarminService.shared.fetchMetricHistory(startDate: start, endDate: end)
        async let settingsTask = GarminService.shared.syncUserSettings()
        let history = await historyTask
        // Training zones + max HR are the only markers the range endpoints don't
        // cover (see GarminService.syncUserSettings).
        let (text, settings) = await settingsTask
        if !history.isEmpty { store.ingestMetrics(history) }
        if let settings {
            // No later than the window's start: on a first sync the activities it
            // covers are not stored yet.
            store.ingestMetrics(Self.metrics(fromGarminSettings: settings, date: Date(),
                                             maxHRSeed: store.seedDate(for: "max_hr").map { min($0, from) }))
        }
        return text
    }

    /// Manual full metric refresh for the `sync_user_settings` coach tool: pulls a
    /// recent window of wellness + historical-performance history and the training
    /// zones into the store. Returns a summary string for the coach.
    func refreshGarminMetrics(days: Int = 30) async -> String {
        let today = Date()
        guard let from = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: today)) else {
            return "✗ Error: could not compute the sync window."
        }
        return await syncGarminMetrics(from: from, to: today)
    }

    // MARK: - Scheduled-workout sync (planned calendar items)

    /// Window the scheduled-workout mirror covers: a week back through four weeks
    /// ahead of today. A week back keeps recently-passed planned sessions visible.
    private static let scheduledLookbackDays = 7
    private static let scheduledLookaheadDays = 28

    /// Pull PLANNED workouts from the active source's calendar into the local
    /// scheduled-workout store, replacing that source's items in the window so
    /// device-side deletions are reflected. Best-effort: a no-op for sources
    /// without a calendar (Apple Health) or when Garmin isn't authenticated.
    func syncScheduledWorkouts(source: DataSource) async {
        guard source == .garmin, await GarminAuth.shared.isAuthenticated else { return }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        guard let from = cal.date(byAdding: .day, value: -Self.scheduledLookbackDays, to: today),
              let to = cal.date(byAdding: .day, value: Self.scheduledLookaheadDays, to: today) else { return }
        // includeCompleted:false — this path mirrors only planned workouts; completed
        // activities are synced separately by getActivities, so fetching them here (a
        // paginated getActivitiesByDate) would be pure redundant network work.
        let result = await GarminService.shared.getWorkouts(
            startDate: DateFormatter.ymd.string(from: from),
            endDate: DateFormatter.ymd.string(from: to),
            includeCompleted: false
        )
        // A failed fetch returns "✗ …"; feeding that to replaceScheduled would wipe
        // the local mirror to match an empty result, so bail before touching it.
        guard !result.hasPrefix("✗"), let scheduled = Self.parseScheduledWorkouts(result) else { return }
        // Detect TriGenius plans the athlete deleted on Garmin's side: a local plan
        // whose recorded Garmin id is no longer in the calendar. Clear the dead ref so
        // the write-target reconcile re-creates it (local plans are authoritative).
        let presentGarminIds = Set(scheduled.compactMap { $0["workout_id"].map { "\($0)" } })
        store.clearStaleWriteRefs(target: "garmin", present: presentGarminIds, from: from, to: to)
        let thresholds = store.latestSnapshot()
        // Skip Garmin workouts that are TriGenius's own local plans pushed to Garmin —
        // they already exist locally (as `local:` rows referencing this Garmin id), so
        // re-mirroring them as separate `garmin:` rows would duplicate them. Their
        // calendar item still names the activity that completed them, though — apply
        // that authoritative link to the local plan so its actuals fold in (and a
        // manual mispairing is corrected).
        let ownPushed = store.externalRefIds(target: "garmin", source: "local")
        var ownLinks: [String: String] = [:]
        var foreign: [[String: Any]] = []
        for item in scheduled {
            guard let wid = item["workout_id"].map({ "\($0)" }), ownPushed.contains(wid) else {
                foreign.append(item)
                continue
            }
            if let aid = item["associated_activity_id"].map({ "\($0)" }) { ownLinks[wid] = aid }
        }
        store.applyProviderCompletions(target: "garmin", links: ownLinks)
        let planned = foreign.compactMap { Self.scheduledDTO(from: $0, thresholds: thresholds) }
        store.replaceScheduled(source: "garmin", from: from, to: to, with: planned)
    }

    /// Extract the `scheduled` array from `getWorkouts`'s "✓ …\n<json>" output.
    private static func parseScheduledWorkouts(_ result: String) -> [[String: Any]]? {
        guard let brace = result.firstIndex(of: "{") else { return nil }
        let json = String(result[brace...])
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scheduled = obj["scheduled"] as? [[String: Any]] else { return nil }
        return scheduled
    }

    /// Map a `getWorkouts` scheduled item to a scheduled-workout DTO. The editable
    /// content lives under `workout_data` (completed activities are in a separate
    /// array and never reach here).
    private static func scheduledDTO(from item: [String: Any], thresholds: PerformanceSnapshot) -> IngestedScheduledWorkout? {
        guard let dateStr = item["date"] as? String, let date = DateFormatter.ymd.date(from: dateStr) else { return nil }
        let id = item["workout_id"].map { "garmin:\($0)" } ?? "garmin:\(dateStr)"
        let data = item["workout_data"] as? [String: Any] ?? [:]
        let sport = data["sport"] as? String ?? "other"
        let steps = data["steps"] as? [[String: Any]] ?? []
        // Intensity-based planned TSS from the workout's structured steps; nil falls
        // back to the duration heuristic at read time.
        let targetTSS = PlannedTSS.estimate(
            compactSteps: steps,
            family: SportFamily(sportKey: sport),
            thresholds: thresholds
        )
        // Persist the structure verbatim so the UI can render it (see
        // `WorkoutRecord.stepsJSON`). No extra API calls — these steps were
        // already fetched for the TSS estimate above.
        // Sorted, so that the same steps are the same string on the next sync.
        let stepsJSON = (try? JSONSerialization.data(withJSONObject: steps, options: .sortedKeys))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return IngestedScheduledWorkout(
            id: id,
            source: "garmin",
            date: date,
            sport: sport,
            name: data["name"] as? String ?? "Scheduled Workout",
            targetDurationMinutes: (data["duration_minutes"] as? NSNumber)?.doubleValue ?? 0,
            targetDistanceMeters: (data["distance_meters"] as? NSNumber)?.doubleValue ?? 0,
            targetTSS: targetTSS,
            notes: data["description"] as? String ?? "",
            stepsJSON: stepsJSON,
            poolLengthMeters: Coerce.double(data["pool_length"]).flatMap { $0 > 0 ? $0 : nil },
            associatedActivityId: item["associated_activity_id"].map { "\($0)" },
            isAdaptiveSuggestion: item["adaptive_suggestion"] as? Bool ?? false
        )
    }

    // MARK: - Garmin settings → performance metrics

    /// Map the dict returned by `GarminService.syncUserSettings()` into time-series
    /// metric records. Scoped to what the range endpoints don't provide — max HR
    /// and the HR/power zones; the FTP/VO2max/threshold/CSS/weight series come from
    /// `GarminService.fetchMetricHistory`. Shared by the launch/dashboard sync and
    /// the `sync_user_settings` coach tool so both ingest the same way.
    /// `maxHRSeed` is the date a first HRmax belongs on, or nil when one is already
    /// stored. HRmax is an athlete constant and the dominant input to every threshold
    /// estimate — 4 bpm is worth up to 10 s/km of LT pace — so it is taken from the
    /// watch profile **once** and never re-synced: whatever the watch still has
    /// configured never replaces it, and the athlete's own entry outranks it
    /// (`PerformanceHistory.manualFirstKeys`). Written as `garmin`, so deleting the
    /// Garmin data takes it along and leaves the athlete's own entries.
    static func metrics(fromGarminSettings settings: [String: Any], date: Date,
                        maxHRSeed: Date?) -> [IngestedMetric] {
        var out: [IngestedMetric] = []
        if let maxHRSeed, let maxHR = (settings["max_hr"] as? NSNumber)?.doubleValue, maxHR > 0 {
            out.append(IngestedMetric(metricKey: "max_hr", value: maxHR, unit: "bpm",
                                      source: "garmin", date: maxHRSeed))
        }
        out += zoneMetrics(settings["hr_zones"], prefix: "hr_zone", unit: "bpm", source: "garmin", date: date)
        out += zoneMetrics(settings["power_zones"], prefix: "power_zone", unit: "watts", source: "garmin", date: date)
        return out
    }

    /// Map the imported profile scalars (FTP, CSS, VO2max, lactate-threshold HR, max
    /// HR, weight, HR/power zones) into time-series metric records, for the manual
    /// `coach_memory.json` import. Marked `source: "manual"` — these are athlete-supplied.
    static func metrics(fromProfile p: UserProfile, date: Date) -> [IngestedMetric] {
        var out: [IngestedMetric] = []
        if let ftp = p.ftp {
            out.append(IngestedMetric(metricKey: "cycling_ftp", value: Double(ftp), unit: "watts", source: "manual", date: date))
        }
        // CSS is stored as raw speed (m/s); convert the profile's "m:ss"/100m pace.
        if let css = p.cssPace, let secs = paceSeconds(from: css), secs > 0 {
            out.append(IngestedMetric(metricKey: "swim_css_speed", value: 100.0 / secs, unit: "m_per_s", source: "manual", date: date))
        }
        if let vo2 = p.vo2max {
            out.append(IngestedMetric(metricKey: "vo2max_running", value: vo2, unit: "ml_kg_min", source: "manual", date: date))
        }
        if let lthr = p.lactateThrHR {
            out.append(IngestedMetric(metricKey: "lactate_threshold_hr", value: Double(lthr), unit: "bpm", source: "manual", date: date))
        }
        if let maxHR = p.maxHR {
            out.append(IngestedMetric(metricKey: "max_hr", value: Double(maxHR), unit: "bpm", source: "manual", date: date))
        }
        if let weight = p.weightKg {
            out.append(IngestedMetric(metricKey: "weight_kg", value: weight, unit: "kg", source: "manual", date: date))
        }
        out += zoneMetrics(p.zones["hr_zones"], prefix: "hr_zone", unit: "bpm", source: "manual", date: date)
        out += zoneMetrics(p.zones["power_zones"], prefix: "power_zone", unit: "watts", source: "manual", date: date)
        return out
    }

    /// Parse a "m:ss" pace string into seconds (inverse of `GarminTransform.speedToPace`).
    static func paceSeconds(from pace: String) -> Double? {
        let parts = pace.split(separator: ":")
        guard parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]) else { return nil }
        return Double(m * 60 + s)
    }

    /// Decompose a zone dict (`["z1": [lo, hi], … "z5": [lo, hi]]`) into one
    /// numeric metric per zone upper bound (`<prefix>1_upper` … `<prefix>5_upper`),
    /// so each boundary becomes a chartable time series. The lower bound of zone N
    /// equals the upper of zone N-1 (zone 1's lower is 0), so storing uppers is
    /// lossless. Shared by Garmin sync and the one-time migration.
    static func zoneMetrics(_ zones: Any?, prefix: String, unit: String, source: String, date: Date) -> [IngestedMetric] {
        guard let zones = zones as? [String: Any] else { return [] }
        var out: [IngestedMetric] = []
        for n in 1...5 {
            guard let bounds = zones["z\(n)"] as? [Any], bounds.count >= 2,
                  let upper = (bounds[1] as? NSNumber)?.doubleValue, upper > 0 else { continue }
            out.append(IngestedMetric(metricKey: "\(prefix)\(n)_upper", value: upper, unit: unit, source: source, date: date))
        }
        return out
    }

    /// Calendar days an incremental sync reaches back, or nil if never synced
    /// (→ full backfill): from the last sync's start-of-day, and never fewer than
    /// `lookbackDays` — a watch can hand a workout to its provider days after it
    /// was recorded, behind a sync that already ran.
    private func windowDays(since last: Date?) -> Int? {
        guard let last else { return nil }
        let cal = Calendar.current
        let from = cal.startOfDay(for: last)
        let to = cal.startOfDay(for: Date())
        return max(Self.lookbackDays, cal.dateComponents([.day], from: from, to: to).day ?? 0)
    }

    // MARK: - Coach read path — unified workouts (planned + completed, local)

    /// Serve the unified `get_workouts` from the local store. `status` selects the
    /// sections (`planned` open plans / `completed` finished activities / both), so
    /// completed rows never arrive via two tools. Completed rows are projected to the
    /// lean, TSS-focused view (`CoachActivityProjection`); `detailed` expands them to
    /// the per-lap breakdown, capped to 5. Each planned row carries its `workout_id`
    /// + a ready-to-reuse `workout_data` for modify/move/delete. Source-agnostic.
    func workouts(status: String, sport: String?, from: Date?, to: Date?, limit: Int, detailed: Bool) async -> String {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let wantPlanned = status != "completed"
        let wantCompleted = status != "planned"
        let start = from ?? cal.date(byAdding: .day, value: -14, to: today)!
        let end = to ?? cal.date(byAdding: .day, value: wantPlanned ? 28 : 0, to: today)!
        let cap = max(detailed ? min(limit, 5) : limit, 0)

        var data: [String: Any] = [
            "range": ["start": DateFormatter.ymd.string(from: start),
                      "end": DateFormatter.ymd.string(from: max(start, end))]
        ]
        var counts: [String] = []

        if wantCompleted {
            var completed = bySport(store.activities(from: start, to: end), sport)
            if completed.isEmpty, store.activities(since: nil).isEmpty {
                // First launch: the DB can be empty before the initial sync lands.
                await syncAll(AppSettings.storedReadSources())
                completed = bySport(store.activities(from: start, to: end), sport)
            }
            let rows = completed.prefix(cap).map { completedRow($0, detailed: detailed) }
            data["completed"] = rows
            counts.append("\(rows.count) completed")
        }
        if wantPlanned {
            let recovery = store.recoveryWeeks()
            let rows = bySport(store.openScheduledWorkouts(from: start, to: end), sport)
                .prefix(cap).map { plannedRow($0, recovery: recovery) }
            data["planned"] = rows
            counts.append("\(rows.count) planned")
        }
        return "✓ Retrieved \(counts.joined(separator: " + ")) workouts (local)\n\(String(compactJSON: data))"
    }

    private func bySport(_ records: [WorkoutRecord], _ sport: String?) -> [WorkoutRecord] {
        guard let sport, !sport.isEmpty else { return records }
        return records.filter { SportFamily.matches(storedSport: $0.sport, filter: sport) }
    }

    private func completedRow(_ rec: WorkoutRecord, detailed: Bool) -> [String: Any] {
        let details = rec.details
        var row = detailed
            ? CoachActivityProjection.detail(details, tss: rec.tss, tssBasis: rec.tssBasis)
            : CoachActivityProjection.summary(details, tss: rec.tss, tssBasis: rec.tssBasis)
        row["loads"] = rec.tissueImpact?.text
        if rec.deload == .applied { row["deload"] = "applied: \(TrainingContext.lighterMark)" }
        return row
    }

    private func plannedRow(_ rec: WorkoutRecord, recovery: Set<Date>) -> [String: Any] {
        var row: [String: Any] = [
            "workout_id": rec.id,
            "date": DateFormatter.ymd.string(from: rec.date),
            "sport": rec.sport,
        ]
        row["loads"] = rec.tissueImpact?.text
        if rec.raceLoad != nil {
            row["name"] = rec.name
            row["race_event_id"] = String(rec.id.dropFirst("race:".count))
            row["expected_tss"] = Int(rec.resolvedTargetTSS)
            row["expected_minutes"] = Int(rec.plannedDurationMinutes.rounded())
        } else {
            row["workout_data"] = WorkoutPayloadBuilder.workoutData(from: rec)
            if rec.isAdaptiveSuggestion { row["adaptive_suggestion"] = true }
            if let templateId = rec.templateId { row["template_id"] = templateId }
            if rec.isRecurring { row["recurring"] = true }
            if rec.awaitsDeload(recovery) { row["deload"] = "pending" } else if rec.deload == .applied { row["deload"] = "applied" }
        }
        return row
    }

    // MARK: - Write-target reconciliation (no plan lost on target switch)

    /// Push every open future plan that the (newly selected) `target` hasn't seen yet
    /// onto it, recording the returned external id. Called on launch and whenever the
    /// write target changes, so switching targets never loses an upcoming plan.
    /// `extendingSeries` is off before a sync: this device's rules may be older than the
    /// other's, and it would plan days of a series that has ended there.
    func reconcileWriteTarget(_ target: WriteTarget, extendingSeries: Bool = true) async {
        if extendingSeries { await planRecurrences() }
        let syncTarget = makeTarget(target)
        let isAvailable = await syncTarget.isAvailable
        await freezeDuePlans(on: syncTarget, isAvailable: isAvailable)
        guard isAvailable else { return }
        // Ids, not rows: the athlete may delete one during a push.
        for id in store.plansMissingRef(target: target.refKey, from: Date()).filter({ !$0.isHeld }).map(\.id) {
            guard let plan = store.scheduledWorkout(id: id), !plan.isCompleted, plan.externalId(for: target) == nil else { continue }
            let payload = PlannedWorkout(
                workoutData: WorkoutPayloadBuilder.workoutData(from: plan),
                date: DateFormatter.ymd.string(from: plan.date)
            )
            let result = await syncTarget.schedule(payload)
            if result.success, let ext = result.externalId {
                store.setExternalRef(id: id, target: target.refKey, externalId: ext)
            }
        }
        // Push first so re-created plans are in the live set, then drop whatever the
        // target still holds for a plan that's gone (deleted outside `deletePlan`, or
        // a ref lost to a store reset) — the watch otherwise keeps stale workouts.
        await syncTarget.prune(keeping: store.liveExternalRefIds(target: target.refKey))
    }

    // MARK: - Plan CRUD (local source of truth + active-target push)
    //
    // The single write path for planned workouts, shared by the coach's scheduling
    // tools and the calendar's workout editor: every write lands in the local store
    // first (source of truth), then pushes to the active write target. A failed push
    // keeps the local plan; `reconcileWriteTarget` re-pushes it. A read-only row
    // (`WorkoutRecord.isReadOnly`) is not a plan here. A caller may hold the id a plan had
    // at its provider (`scheduledWorkout(id:)`): every write goes on with the row's own.

    private func editablePlan(id: String) -> WorkoutRecord? {
        store.scheduledWorkout(id: id).flatMap { $0.isReadOnly ? nil : $0 }
    }

    /// Where a plan's edits go: a plan mirrored from a provider back to that provider
    /// (every sync re-mirrors it from there), a local plan to the active write target.
    private func pushTarget(for plan: WorkoutRecord) -> WriteTarget {
        WriteTarget.allCases.first { $0.refKey == plan.source } ?? AppSettings.storedWriteTarget()
    }

    /// Pass a change of the plan `id` on to the targets besides `active` that hold it: one
    /// made in Garmin Connect stays there while new plans go to the watch, and so does one
    /// pushed before the write target changed. A target that can't be written to right now
    /// is left out. Returns the one that failed, else `result` under `active`.
    private func passOn(id: String, after result: WorkoutWriteResult, on active: WriteTarget,
                        _ change: (WorkoutSyncTarget, String) async -> WorkoutWriteResult) async -> (target: WriteTarget, result: WorkoutWriteResult) {
        var outcome = (target: active, result: result)
        for other in WriteTarget.allCases where other != active {
            guard let ref = store.scheduledWorkout(id: id)?.externalId(for: other) else { continue }
            let target = makeTarget(other)
            guard await target.isAvailable else { continue }
            let sent = await change(target, ref)
            if !sent.success, outcome.result.success { outcome = (other, sent) }
        }
        return outcome
    }

    /// Create a locally-owned plan from a raw `workout_data` dict (run through
    /// `prepared` — the one normalization path) and push it to the active write
    /// target, unless its automatic values wait to be set. `templateId` links it
    /// to the library template it came from. Rejected (implausible) input is
    /// never written. A plan already due is lightened at once where `deload` or the
    /// season plan says so. `id` is a new plan's own (`WeekLayout.planId`), never one that
    /// exists. `onStored` gets the plan's id once it is stored, before the push.
    func addPlan(workoutData raw: [String: Any], date: Date, startMinute: Int? = nil,
                 templateId: String? = nil, deload: Deload.State = .season, id: String = "local:\(UUID().uuidString)",
                 onStored: (String) -> Void = { _ in }) async -> PlanWriteResult {
        let writeTarget = AppSettings.storedWriteTarget()
        let lightens = isLightened(deload, sport: raw["sport"], on: date)
        let (workoutData, notes, errors) = prepared(raw, on: date, lightened: lightens)
        guard errors.isEmpty else { return .rejected(errors) }
        store.ingestScheduled([makePlan(id: id, workoutData: workoutData, date: date, deload: lightens ? .applied : deload)])
        if let startMinute { store.setScheduledStartMinute(id: id, minute: startMinute) }
        if let templateId { store.linkTemplate(planId: id, templateId: templateId) }
        onStored(id)
        let name = workoutData["name"] as? String ?? "Workout"
        if store.scheduledWorkout(id: id)?.isHeld == true {
            return .success(.held(planId: id, name: name, notes: notes, target: writeTarget, date: date))
        }
        let payload = PlannedWorkout(workoutData: workoutData, date: DateFormatter.ymd.string(from: date))
        let result = await makeTarget(writeTarget).schedule(payload)
        if result.success, let ext = result.externalId {
            store.setExternalRef(id: id, target: writeTarget.refKey, externalId: ext)
        }
        return .success(PlanWriteOutcome(planId: id, name: name,
                                notes: notes, targetName: writeTarget.displayName,
                                pushed: result.success, pushMessage: result.success ? "" : result.message))
    }

    /// Merge-update a plan's content from a (possibly partial) `workout_data` dict:
    /// steps are re-normalized when the dict carries `steps`, and the target TSS
    /// recomputed when `steps` or `sport` change (the sport family picks the
    /// threshold the estimate scores against); other fields update only when
    /// present. Returns nil when no plan with `id` exists. Rejected (implausible)
    /// edits leave the stored plan untouched. `replacing` takes `raw` as the whole
    /// content: what it lacks is cleared. `deload` sets whether the plan is lightened,
    /// and does it at once when its day is due; without it an edit never does.
    func updatePlan(id requested: String, workoutData raw: [String: Any], replacing: Bool = false,
                    deload: Deload.State? = nil) async -> PlanWriteResult? {
        guard let existing = editablePlan(id: requested) else { return nil }
        let id = existing.id
        let writeTarget = pushTarget(for: existing)
        let lightens = !existing.isCompleted && deload.map { isLightened($0, sport: existing.sport, on: existing.date) } == true
            && existing.source == "local"
        let editsSteps = replacing || raw["steps"] != nil || lightens
        // Normalize the stored plan overlaid with the edits — never the partial
        // dict alone, or the normalizer invents defaults ("Other", pool length,
        // wrong sport for banding) for fields the plan already has.
        let content = replacing ? raw : WorkoutPayloadBuilder.workoutData(from: existing).merging(raw) { _, edit in edit }
        if lightens, let ref = existing.externalId(for: writeTarget) {
            let (full, notes, errors) = WorkoutNormalizer.normalize(content, thresholds: store.latestSnapshot())
            guard errors.isEmpty else { return .rejected(errors) }
            write(full, to: existing, replacing: replacing, deload: deload)
            let name = existing.name
            let (sentTo, result) = await freezeOnTarget(id: id, ref: ref, target: makeTarget(writeTarget))
            return .success(PlanWriteOutcome(planId: id, name: name, notes: notes, targetName: sentTo.displayName,
                                             pushed: result.success, pushMessage: result.success ? "" : result.message))
        }
        let (workoutData, notes, errors) = editsSteps ? prepared(content, on: existing.date, lightened: lightens) : (raw, [], [])
        guard errors.isEmpty else { return .rejected(errors) }
        if raw.isEmpty, !lightens {
            if let deload { store.updateScheduledContent(id: id, deload: deload) }
            return .success(PlanWriteOutcome(planId: id, name: existing.name, notes: [], targetName: writeTarget.displayName,
                                             pushed: true, pushMessage: ""))
        }
        write(workoutData, to: existing, editsSteps: editsSteps, replacing: replacing, deload: lightens ? .applied : deload)
        guard let updated = store.scheduledWorkout(id: id) else { return nil }
        if updated.isHeld {
            return .success(.held(planId: id, name: updated.name, notes: notes, target: writeTarget, date: updated.date))
        }
        let payload = PlannedWorkout(workoutData: WorkoutPayloadBuilder.workoutData(from: updated),
                                     date: DateFormatter.ymd.string(from: updated.date))
        let name = updated.name
        let target = makeTarget(writeTarget)
        let result: WorkoutWriteResult
        if let ext = updated.externalId(for: writeTarget) {
            result = await target.update(externalId: ext, payload)
        } else {
            result = await target.schedule(payload)
            if result.success, let ext = result.externalId {
                store.setExternalRef(id: id, target: writeTarget.refKey, externalId: ext)
            }
        }
        let (sentTo, sent) = await passOn(id: id, after: result, on: writeTarget) { await $0.update(externalId: $1, payload) }
        return .success(PlanWriteOutcome(planId: id, name: name, notes: notes,
                                targetName: sentTo.displayName,
                                pushed: sent.success, pushMessage: sent.success ? "" : sent.message))
    }

    /// Store `workoutData` as the content of `plan`, with the TSS its steps give.
    private func write(_ workoutData: [String: Any], to plan: WorkoutRecord, editsSteps: Bool = true, replacing: Bool = false,
                       deload: Deload.State? = nil) {
        let steps = workoutData["steps"] as? [[String: Any]] ?? []
        let targetTSS: Double?? = (editsSteps || workoutData["sport"] != nil)
            ? .some(PlannedTSS.estimate(compactSteps: editsSteps ? steps : (WorkoutPayloadBuilder.parseSteps(plan.stepsJSON) ?? []),
                                        family: SportFamily(sportKey: workoutData["sport"] as? String ?? plan.sport),
                                        thresholds: store.latestSnapshot()))
            : nil
        store.updateScheduledContent(
            id: plan.id,
            sport: workoutData["sport"] as? String,
            name: workoutData["name"] as? String,
            targetDurationMinutes: (workoutData["duration_minutes"] as? NSNumber)?.doubleValue ?? (replacing ? 0 : nil),
            targetDistanceMeters: (workoutData["distance_meters"] as? NSNumber)?.doubleValue ?? (replacing ? 0 : nil),
            targetTSS: targetTSS,
            notes: workoutData["description"] as? String ?? (replacing ? "" : nil),
            stepsJSON: editsSteps ? WorkoutPayloadBuilder.stepsJSON(steps) : nil,
            poolLengthMeters: (workoutData["pool_length"] as? NSNumber)?.doubleValue ?? (replacing ? 0 : nil),
            deload: deload
        )
    }

    /// Move a plan to a new day locally, then on the active write target (content
    /// unchanged) — a plan whose automatic values wait is frozen once the new
    /// day is due. Returns nil when no plan with `id` exists.
    func movePlan(id requested: String, to date: Date) async -> PlanWriteOutcome? {
        guard let rec = editablePlan(id: requested) else { return nil }
        let id = rec.id
        let writeTarget = pushTarget(for: rec)
        let fromDate = DateFormatter.ymd.string(from: rec.date)
        let toDate = DateFormatter.ymd.string(from: date)
        store.moveScheduledWorkout(id: id, to: date)
        let name = rec.name
        let target = makeTarget(writeTarget)
        if rec.isHeld {
            let content = WorkoutPayloadBuilder.workoutData(from: rec)
            // Automatic values can be added to a plan that is on the target already.
            if let ext = rec.externalId(for: writeTarget) {
                let moved = await target.move(externalId: ext, to: toDate, from: fromDate)
                guard moved.success else {
                    return PlanWriteOutcome(planId: id, name: name, notes: [], targetName: writeTarget.displayName,
                                            pushed: false, pushMessage: moved.message)
                }
            }
            let (sentTo, sent) = await passOn(id: id, after: .init(success: true, externalId: nil, message: ""), on: writeTarget) {
                await $0.move(externalId: $1, to: toDate, from: fromDate)
            }
            guard sent.success else {
                return PlanWriteOutcome(planId: id, name: name, notes: [], targetName: sentTo.displayName,
                                        pushed: false, pushMessage: sent.message)
            }
            if PlanResolution.isDue(date), case .success(let outcome)? = await updatePlan(id: id, workoutData: content) {
                return outcome
            }
            return .held(planId: id, name: name, notes: [], target: writeTarget, date: date)
        }
        let result: WorkoutWriteResult
        if let ext = rec.externalId(for: writeTarget) {
            result = await target.move(externalId: ext, to: toDate, from: fromDate)
        } else {
            let payload = PlannedWorkout(workoutData: WorkoutPayloadBuilder.workoutData(from: rec), date: toDate)
            result = await target.schedule(payload)
            if result.success, let ext = result.externalId {
                store.setExternalRef(id: id, target: writeTarget.refKey, externalId: ext)
            }
        }
        let (sentTo, sent) = await passOn(id: id, after: result, on: writeTarget) {
            await $0.move(externalId: $1, to: toDate, from: fromDate)
        }
        return PlanWriteOutcome(planId: id, name: name, notes: [],
                                targetName: sentTo.displayName,
                                pushed: sent.success, pushMessage: sent.success ? "" : sent.message)
    }

    /// Delete a planned workout locally and from *every* write target it was pushed
    /// to — not just the active one. A plan pushed to Garmin while the write target
    /// is now the Apple Watch would otherwise be orphaned on Garmin. One day of a
    /// series is skipped in its rule, or it would be planned again.
    @discardableResult
    func deletePlan(id requested: String) async -> Bool {
        guard let id = editablePlan(id: requested)?.id else { return false }
        if let slot = Recurrence.slot(ofPlan: id), let template = store.template(id: slot.template),
           var rule = Recurrence(json: template.recurrenceJSON), !rule.skipped.contains(slot.day) {
            rule.skipped.append(slot.day)
            store.setRecurrence(rule, of: template)
        }
        return await removePlan(id: id)
    }

    private func removePlan(id: String) async -> Bool {
        guard let rec = editablePlan(id: id) else { return false }
        let refs = WriteTarget.allCases.compactMap { target in rec.externalId(for: target).map { (target, $0) } }
        for (wt, ext) in refs {
            _ = await makeTarget(wt).delete(externalId: ext)
        }
        store.deleteScheduledWorkout(id: id)
        return true
    }

    /// Record a finished live strength session as the completed half of its plan:
    /// an `app:` activity linked to the plan before it is ingested, so the ingest
    /// folds it in like any linked activity and scores it the same way. Its heart
    /// rate (and so its TL) is read from the session's Apple Health `workout` by
    /// the same extraction as any Apple Health activity; without one it has none.
    /// Saving a session again writes the same activity.
    func saveLiveStrength(_ session: StrengthSession, workout: HKWorkout?) async {
        let id = session.activityId
        let start = session.startedAt
        let end = session.endedAt ?? .now
        let minutes = (session.elapsed(at: end) / 6).rounded() / 10
        var details: [String: Any] = [
            "id": id, "name": session.planName, "sport": session.sport,
            "date": DateFormatter.ymd.string(from: start),
            "time": MinuteOfDay.format(MinuteOfDay.of(start)),
            "end_time": MinuteOfDay.format(MinuteOfDay.of(end)),
            "duration_minutes": minutes,
            "strength": ["exercises": StrengthSets.entries(session.performed)],
        ]
        if let rpe = session.rpe { details["rpe"] = rpe }
        var streamsData = Data()
        var zoneSamples: ZoneSamples = [:]
        if let workout, let recorded = try? await HealthKitService.shared.normalizedRecord(for: workout) {
            for key in ["avg_hr", "max_hr", "calories"] where !(recorded.record[key] is NSNull) {
                details[key] = recorded.record[key]
            }
            streamsData = recorded.streamsData
            zoneSamples = recorded.zoneSamples
        }
        await store.ingest([IngestedActivity(
            id: id, source: "app", date: Calendar.current.startOfDay(for: start),
            sport: session.sport, name: session.planName, durationMinutes: minutes, distanceKm: 0,
            detailsJSON: String(compactJSON: details), powerCurveJSON: "", paceCurveJSON: "",
            streamsData: streamsData, segmentsJSON: "", zoneSamples: zoneSamples, legZoneSamples: [:]
        )], completing: session.planId)
    }

    /// Display snapshot of a plan for the chat's mutation cards (modify
    /// before/after, move-from, delete): the fields the card shows plus the
    /// canonical `workout_data` the diff compares — always the *stored* state,
    /// never the tool's request.
    func plannedSnapshot(id: String) -> (name: String, sport: String, date: Date, workoutData: [String: Any], deload: Deload.State)? {
        guard let rec = editablePlan(id: id) else { return nil }
        return (rec.name, rec.sport, rec.date, WorkoutPayloadBuilder.workoutData(from: rec), rec.deload)
    }

    /// Revert a plan change the coach made, from the card that reported it. Each
    /// case is the inverse write through the same CRUD the change came through,
    /// so the target push and the store stay in step. Returns false when the
    /// plan it would act on is gone (deleted since, or never stored).
    @discardableResult
    func applyUndo(_ undo: ChatCard.PlanUndo) async -> Bool {
        switch undo {
        case .deletePlan(let id):
            return await deletePlan(id: id)
        case .restorePlan(let id, let json, let deload):
            guard let data = json.jsonObject else { return false }
            if case .success = await updatePlan(id: id, workoutData: data, deload: deload) { return true }
            return false
        case .movePlan(let id, let date):
            return await movePlan(id: id, to: date) != nil
        case .recreatePlan(let json, let date, let deload):
            guard let data = json.jsonObject else { return false }
            if case .success = await addPlan(workoutData: data, date: date, deload: deload) { return true }
            return false
        }
    }

    // MARK: - Automatic values (`PlanResolution`)

    /// `raw` normalized for a plan on `date` — a `target_percent` set against
    /// the current thresholds — and, once the day is due, frozen: auto-load
    /// weights set from the last sessions, then the session `lightened` (its −10 % is off
    /// the weight that is due), the markers dropped.
    private func prepared(_ raw: [String: Any], on date: Date, lightened: Bool) -> (workoutData: [String: Any], notes: [String], errors: [String]) {
        let thresholds = store.latestSnapshot()
        var (data, notes, errors) = WorkoutNormalizer.normalize(raw, thresholds: thresholds)
        if PlanResolution.isDue(date), let steps = data["steps"] as? [[String: Any]], lightened || PlanResolution.isRelative(steps) {
            data["steps"] = store.progressing(steps)
            if lightened {
                data = Deload.apply(to: data, family: SportFamily(sportKey: Coerce.token(data["sport"] as? String)), thresholds: thresholds)
            }
            data["steps"] = PlanResolution.frozen(data["steps"] as? [[String: Any]] ?? [])
        }
        return (data, notes, errors)
    }

    /// Whether a plan written now for `date` is stored in its lighter version (`Deload`).
    private func isLightened(_ deload: Deload.State, sport: Any?, on date: Date) -> Bool {
        PlanResolution.isDue(date) && Deload.isPending(deload, family: SportFamily(sportKey: Coerce.token(sport as? String)),
                                                       date: date, recovery: store.recoveryWeeks())
    }

    /// Set the automatic values of every plan whose day is due and lighten it where it
    /// has to be. One the target doesn't have yet is stored first and pushed by
    /// `updatePlan`, or later as a plan without a ref. One it has waits for the target.
    private func freezeDuePlans(on target: WorkoutSyncTarget, isAvailable: Bool) async {
        let today = Calendar.current.startOfDay(for: .now)
        for id in store.duePlans(through: PlanResolution.freezeLimit()).map(\.id) {
            guard let plan = store.scheduledWorkout(id: id), !plan.isCompleted else { continue }
            // A day that is over is no longer worth waiting for the target.
            if plan.date >= today, let ref = plan.externalId(for: target.target) {
                if isAvailable { _ = await freezeOnTarget(id: id, ref: ref, target: target) }
            } else {
                _ = await updatePlan(id: id, workoutData: WorkoutPayloadBuilder.workoutData(from: plan), deload: plan.deload)
            }
        }
    }

    /// Freeze a plan the target has already: there first, and stored only once the target
    /// took it. A failed push leaves the plan due, for the next reconcile to repeat; so does
    /// a push the app never got to store, and as the stored plan is still the full one, the
    /// same version is sent again.
    private func freezeOnTarget(id: String, ref: String, target: WorkoutSyncTarget) async -> (WriteTarget, WorkoutWriteResult) {
        func version(_ plan: WorkoutRecord) -> NSDictionary {
            WorkoutPayloadBuilder.workoutData(from: plan)
                .merging(["date": plan.date, "deload": plan.deloadState, "completed": plan.isCompleted]) { $1 } as NSDictionary
        }
        guard let plan = store.scheduledWorkout(id: id) else { return (target.target, .failure("The workout is gone.")) }
        let before = version(plan)
        let lightens = isLightened(plan.deload, sport: plan.sport, on: plan.date)
        let (workoutData, _, errors) = prepared(WorkoutPayloadBuilder.workoutData(from: plan), on: plan.date, lightened: lightens)
        guard errors.isEmpty else { return (target.target, .failure(errors.joined(separator: "; "))) }
        let payload = PlannedWorkout(workoutData: workoutData, date: DateFormatter.ymd.string(from: plan.date))
        let result = await target.update(externalId: ref, payload)
        guard result.success, let current = store.scheduledWorkout(id: id), !current.isCompleted else { return (target.target, result) }
        guard version(current) == before else {
            // Changed during the push, which may have landed last: the target gets the plan as it is now.
            return (target.target, await target.update(externalId: ref, PlannedWorkout(
                workoutData: WorkoutPayloadBuilder.workoutData(from: current), date: DateFormatter.ymd.string(from: current.date))))
        }
        write(workoutData, to: current, deload: lightens ? .applied : nil)
        return await passOn(id: id, after: result, on: target.target) { await $0.update(externalId: $1, payload) }
    }

    /// Save a library template — new, or `template` replaced — and carry the
    /// change into every plan made from it that is not frozen yet and that the
    /// athlete hasn't changed on its own. The errors that rejected it; empty when saved.
    func saveTemplate(_ workoutData: [String: Any], replacing template: WorkoutTemplate? = nil) async -> [String] {
        let followers: [String] = template.map { template in
            let content = WorkoutNormalizer.content(template.workoutData)
            return store.plans(templateId: template.id, after: PlanResolution.freezeLimit())
                .filter { $0.deload != .applied && WorkoutNormalizer.content(WorkoutPayloadBuilder.workoutData(from: $0)) == content }.map(\.id)
        } ?? []
        let errors = store.saveTemplate(workoutData, replacing: template)
        guard errors.isEmpty, let content = template?.workoutData else { return errors }
        for id in followers {
            _ = await updatePlan(id: id, workoutData: content, replacing: true)
        }
        return []
    }

    // MARK: - Recurring workouts (`Recurrence`)
    //
    // A template's rule becomes ordinary plans, `Recurrence.horizonDays` ahead, on
    // every sync. The plan's id names the template and the day it was planned for, so
    // a moved, changed or done one is never planned twice.

    private func planRecurrences() async {
        for id in store.templates().map(\.id) {
            if let template = store.template(id: id), let rule = Recurrence(json: template.recurrenceJSON) { await planSeries(of: template, rule) }
        }
    }

    /// Plan the days of `rule` that aren't yet, and remove the open ones from today on
    /// that are no longer among them.
    private func planSeries(of template: WorkoutTemplate, _ rule: Recurrence) async {
        let today = Calendar.current.startOfDay(for: .now)
        let rows = store.seriesRows(templateId: template.id)
        let new = rule.upcoming(today: today).filter { rows[DateFormatter.ymd.string(from: $0)] == nil }.map { date in
            let lightens = isLightened(.season, sport: template.sport, on: date)
            return makePlan(id: Recurrence.planId(template: template.id, day: DateFormatter.ymd.string(from: date)),
                            workoutData: prepared(template.workoutData, on: date, lightened: lightens).workoutData, date: date,
                            deload: lightens ? .applied : .season)
        }
        store.ingestScheduled(new)
        for plan in new {
            store.linkTemplate(planId: plan.id, templateId: template.id)
            if let minute = rule.startMinute { store.setScheduledStartMinute(id: plan.id, minute: minute) }
        }

        let open = rows.filter { $0.key >= DateFormatter.ymd.string(from: today) && $0.value.isPlanned && !$0.value.isCompleted }
        guard let last = open.keys.max().flatMap(DateFormatter.ymd.date(from:)) else { return }
        let days = Set(rule.dates(from: today, through: last).map { DateFormatter.ymd.string(from: $0) })
        for id in open.filter({ !days.contains($0.key) }).values.map(\.id) { _ = await removePlan(id: id) }
    }

    /// Repeat `template` by `rule`, or with nil no longer: the open workouts of the
    /// series from today on follow the change. `keeping` stays as a plan of its own.
    func setRecurrence(_ rule: Recurrence?, of template: WorkoutTemplate, keeping planId: String? = nil) async {
        if let plan = planId.flatMap(editablePlan(id:)) { store.setSeries(plan, templateId: nil) }
        let old = Recurrence(json: template.recurrenceJSON)
        let today = Calendar.current.startOfDay(for: .now)
        let open = store.seriesRows(templateId: template.id).values.filter { $0.isPlanned && !$0.isCompleted && $0.date >= today }
        store.setRecurrence(rule, of: template)
        if let rule {
            for plan in open where plan.startMinute == old?.startMinute && plan.startMinute != rule.startMinute {
                store.setScheduledStartMinute(id: plan.id, minute: rule.startMinute)
            }
            await planSeries(of: template, rule)
        } else {
            for id in open.map(\.id) { _ = await removePlan(id: id) }
        }
        await reconcileWriteTarget(AppSettings.storedWriteTarget())
    }

    /// Plan a new workout that repeats by `rule` from its start on. The series hangs on
    /// the library template `templateId` while the content is still the template's and
    /// it doesn't repeat yet, else on a new one. `onStored` gets the first workout's id.
    func addSeries(workoutData: [String: Any], rule: Recurrence, templateId: String? = nil,
                   onStored: (String) -> Void = { _ in }) async -> [String] {
        let (template, errors) = seriesTemplate(workoutData, linked: templateId, day: rule.start)
        guard let template else { return errors }
        store.setRecurrence(rule, of: template)
        let first = Recurrence.planId(template: template.id, day: rule.start)
        await planSeries(of: template, rule)
        onStored(first)
        await reconcileWriteTarget(AppSettings.storedWriteTarget())
        return []
    }

    /// Make the stored plan `id` the first workout of a series. One made at a provider
    /// becomes the app's own with it, as far as the provider leaves it to the athlete.
    func repeatPlan(id: String, rule: Recurrence) async -> [String] {
        guard let asked = editablePlan(id: id), asked.canRepeat else { return [] }
        if asked.isProvidersPlan {
            let target = pushTarget(for: asked)
            if let ref = asked.externalId(for: target), let obstacle = await makeTarget(target).takeOverObstacle(externalId: ref) {
                return [obstacle]
            }
        }
        // A sync may have replaced the row, or an activity completed it, while the provider was asked.
        guard let plan = editablePlan(id: id), plan.canRepeat else { return ["This workout has changed. Open it again to repeat it."] }
        guard let data = WorkoutPayloadBuilder.templateData(from: plan) else { return [PlanSeed.unavailable(plan)] }
        let (template, errors) = seriesTemplate(data, linked: plan.templateId, day: rule.start)
        guard let template else { return errors }
        store.setSeries(plan, templateId: template.id)
        await setRecurrence(rule, of: template)
        return []
    }

    private func seriesTemplate(_ data: [String: Any], linked id: String?, day: String) -> (WorkoutTemplate?, errors: [String]) {
        if let template = id.flatMap(store.template(id:)), template.recurrence == nil,
           store.seriesRows(templateId: template.id)[day] == nil,
           WorkoutNormalizer.content(data) == WorkoutNormalizer.content(template.workoutData) {
            return (template, [])
        }
        let template = WorkoutTemplate()
        let errors = store.saveTemplate(data, replacing: template)
        return (errors.isEmpty ? template : nil, errors)
    }

    /// Delete the workout `id` and every later one of its series, which ends before it.
    func deleteSeries(from id: String) async {
        guard let slot = Recurrence.slot(ofPlan: id) else { return }
        if let template = store.template(id: slot.template), let rule = Recurrence(json: template.recurrenceJSON) {
            store.setRecurrence(rule.ending(before: slot.day), of: template)
        }
        let rows = store.seriesRows(templateId: slot.template).filter { $0.key >= slot.day && !$0.value.isCompleted }
        for id in rows.values.map(\.id) { _ = await removePlan(id: id) }
    }

    /// Delete a template: its upcoming workouts with it, or each left as a plan of its own.
    func deleteTemplate(_ template: WorkoutTemplate, withWorkouts: Bool) async {
        let today = DateFormatter.ymd.string(from: .now)
        let open = store.seriesRows(templateId: template.id).filter { $0.key >= today && $0.value.isPlanned && !$0.value.isCompleted }.map(\.value)
        store.deleteTemplate(template)
        if withWorkouts {
            for id in open.map(\.id) { _ = await removePlan(id: id) }
        } else {
            for plan in open { store.setSeries(plan, templateId: nil) }
        }
    }

    /// Build a local plan DTO from normalized `workout_data`.
    private func makePlan(id: String, workoutData: [String: Any], date: Date, deload: Deload.State) -> IngestedScheduledWorkout {
        let sport = Coerce.token(workoutData["sport"] as? String, default: "other")
        let minutes = (workoutData["duration_minutes"] as? NSNumber)?.doubleValue ?? 0
        let meters = (workoutData["distance_meters"] as? NSNumber)?.doubleValue ?? 0
        let steps = workoutData["steps"] as? [[String: Any]] ?? []
        let targetTSS = PlannedTSS.estimate(
            compactSteps: steps,
            family: SportFamily(sportKey: sport),
            thresholds: store.latestSnapshot()
        )
        let pool = (workoutData["pool_length"] as? NSNumber)?.doubleValue
        return IngestedScheduledWorkout(
            id: id, source: "local", date: date, sport: sport,
            name: workoutData["name"] as? String ?? "Scheduled Workout",
            targetDurationMinutes: minutes,
            targetDistanceMeters: meters > 0 ? meters : 0,
            targetTSS: targetTSS,
            notes: workoutData["description"] as? String ?? "",
            stepsJSON: WorkoutPayloadBuilder.stepsJSON(steps),
            poolLengthMeters: (pool ?? 0) > 0 ? pool : nil,
            deload: deload
        )
    }

}

/// Result of a plan write. The local write is unconditional (the store is the
/// source of truth); `pushed` reports whether the active write target took it,
/// with the target's failure detail in `pushMessage` when it didn't.
struct PlanWriteOutcome {
    let planId: String
    let name: String
    /// `WorkoutNormalizer` adjustments (defaults applied, targets banded).
    let notes: [String]
    let targetName: String
    let pushed: Bool
    let pushMessage: String
    /// The day a plan with automatic values is frozen and pushed; nil once it
    /// has none.
    var heldUntil: Date?

    static func held(planId: String, name: String, notes: [String], target: WriteTarget, date: Date) -> Self {
        PlanWriteOutcome(planId: planId, name: name, notes: notes, targetName: target.displayName,
                         pushed: false, pushMessage: "", heldUntil: PlanResolution.freezeDate(for: date))
    }
}

/// Outcome of `addPlan`/`updatePlan`: either the plan was written (locally, at
/// least), or `WorkoutNormalizer`'s plausibility check rejected it before anything
/// was stored — the reasons are human-readable, meant to be relayed to the coach
/// (or the athlete) verbatim.
enum PlanWriteResult {
    case success(PlanWriteOutcome)
    case rejected([String])
}

extension WorkoutRecord {
    /// The provider id a write target knows this plan by: an explicit `externalRefs`
    /// entry, or — when the plan originated on that target — its raw provider id.
    @MainActor
    func externalId(for target: WriteTarget) -> String? {
        externalRefs[target.refKey] ?? (source == target.refKey ? TrainingDataStore.rawId(id) : nil)
    }
}
