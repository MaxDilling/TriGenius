import Foundation
import OSLog
import SwiftData
import CoreData
import SQLite3

extension Notification.Name {
    /// Posted (on the main actor) whenever the local training store is mutated —
    /// activities, performance metrics or scheduled workouts, from any path
    /// (coach tools, a sync, or a user action). Views that render from a cached
    /// snapshot (Dashboard, Calendar, Statistics) observe this to reload
    /// without triggering a full network re-sync. Emission is coalesced, so a
    /// burst of mutations (one sync) yields a single notification.
    static let trainingDataDidChange = Notification.Name("trigenius.trainingDataDidChange")
    /// Posted by the store, before the matching `trainingDataDidChange`, when its rows
    /// changed under the app: another device's changes arrived or duplicates were merged.
    static let trainingDataDidImport = Notification.Name("trigenius.trainingDataDidImport")
}

// MARK: - Local Time-Series Database
//
// A persistent local store for historical workout data and the single source of
// truth the coach, analytics and UI read from.
//
// `WorkoutRecord` is a TrainingPeaks-style *unified* workout slot: it can carry a
// PLANNED section (targets + structured steps on a future date), a COMPLETED
// section (the finished activity with TSS), or BOTH (a planned session that has
// since been done). `isPlanned` / `isCompleted` flag which sections are present.
// Planned workouts are owned locally and pushed to a write target; each row keeps
// a map of per-target external ids (`externalRefsJSON`) so switching the write
// target can re-push without losing anything.
//
// This is intentionally independent of `coach_memory.json`: the coach memory
// stays the LLM prompt context, while this database is the structured,
// queryable history.

// MARK: - Store

/// Owns the `ModelContainer` and provides upsert + query helpers.
/// MainActor-bound because SwiftData's `ModelContext` is not Sendable.
@MainActor
final class TrainingDataStore {
    static let shared = TrainingDataStore()

    let container: ModelContainer
    var context: ModelContext { container.mainContext }

    /// On-disk path of the backing store (debug display); "in-memory store" for the
    /// fallback configuration.
    var storeFilePath: String {
        container.configurations.first?.url.path ?? "in-memory store"
    }

    /// A single-file copy of the store for the athlete to share. `VACUUM INTO` folds in the
    /// write-ahead log, which copying the file alone would miss.
    func exportCopy() -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TriGenius.store")
        try? FileManager.default.removeItem(at: url)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(storeFilePath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_exec(db, "VACUUM INTO '\(url.path)'", nil, nil, nil) == SQLITE_OK else { return nil }
        return url
    }

    private convenience init() {
        self.init(container: Self.openContainer())
        observeRemoteChanges()
    }

    /// A store over `container` that doesn't watch for CloudKit imports.
    init(container: ModelContainer) {
        self.container = container
        container.mainContext.author = Self.author
        readThrough = newestTransaction()
    }

    private static func openContainer() -> ModelContainer {
        do {
            // The on-disk store mirrors into the private CloudKit database, so the
            // athlete's history/plan/coach-memory follow them across devices. SwiftData
            // syncs silently when signed into iCloud and degrades to a plain local store
            // when not — no code path change either way.
            let config = ModelConfiguration(
                schema: TrainingDataStore.schema,
                cloudKitDatabase: .private("iCloud.net.Narica.TriGenius")
            )
            return try ModelContainer(for: TrainingDataStore.schema, configurations: config)
        } catch {
            // An in-memory fallback keeps the app usable even if the on-disk
            // store can't be opened (e.g. an incompatible migration). No CloudKit here.
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            return try! ModelContainer(for: TrainingDataStore.schema, configurations: config)
        }
    }

    /// A CloudKit merge lands in the store asynchronously; SwiftData posts
    /// `.NSPersistentStoreRemoteChange` when it does — but also for this process's
    /// *own* writes (mirroring/export activity), so launch + sync produce long
    /// notification bursts. Debounced to quiescence: one pass per burst, 1.5 s after
    /// the last notification, instead of one per runloop tick. What the pass
    /// does then depends on whose writes they were (`settleRemoteChanges`).
    private var dedupDebounce: Task<Void, Never>?
    private func observeRemoteChanges() {
        NotificationCenter.default.addObserver(
            forName: .NSPersistentStoreRemoteChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                Perf.event("remoteChange")
                guard let self else { return }
                self.dedupDebounce?.cancel()
                self.dedupDebounce = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    self.settleRemoteChanges()
                }
            }
        }
    }

    /// Marks this app's own transactions in the store's history; an import carries
    /// CloudKit's author.
    static let author = "app"
    /// The last transaction `settleRemoteChanges` has dealt with; nil when unknown.
    private var readThrough: DefaultHistoryToken?
    private var hasDeduplicated = false

    /// Dedup and notify after a burst of store writes.
    ///
    /// An import *always* does both: it can update or delete rows without leaving a
    /// duplicate behind, and the UI must recompute from the merged store. The app's own
    /// writes have notified already, and dedup only when they can have left a duplicate
    /// (`mayDuplicate`). The first burst of a launch always dedups, for an import the
    /// previous run did not live to finish. Unreadable history counts as an import.
    func settleRemoteChanges() {
        let new = readThrough.flatMap { token in
            try? context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>(predicate: #Predicate { $0.token > token }))
        }
        if let new { readThrough = new.last?.token ?? readThrough } else { readThrough = newestTransaction() }
        let imported = new?.contains { $0.author != Self.author } ?? true
        if imported || !hasDeduplicated || new?.contains(where: Self.mayDuplicate) == true {
            let merged = deduplicate()
            hasDeduplicated = true
            if imported || merged {
                NotificationCenter.default.post(name: .trainingDataDidImport, object: self)
                markChanged()
            }
        }
    }

    private func newestTransaction() -> DefaultHistoryToken? {
        var newest = HistoryDescriptor<DefaultHistoryTransaction>(
            predicate: nil, sortBy: [SortDescriptor(\.transactionIdentifier, order: .reverse)])
        newest.fetchLimit = 1
        return try? context.fetchHistory(newest).first?.token
    }

    /// Whether a transaction can have created a duplicate: it inserted a row or changed
    /// what `dedupeWorkouts` identifies a workout by. No write changes another model's key.
    /// A local plan's Garmin id is such a change — the calendar sync may have mirrored the
    /// pushed workout before its id was recorded here.
    static func mayDuplicate(_ transaction: DefaultHistoryTransaction) -> Bool {
        let identity: Set<PartialKeyPath<WorkoutRecord>> = [
            \.id, \.source, \.externalRefsJSON, \.isPlanned, \.isCompleted,
        ]
        return transaction.changes.contains { change in
            switch change {
            case .insert: true
            case .update(let update as DefaultHistoryUpdate<WorkoutRecord>):
                !identity.isDisjoint(with: update.updatedAttributes)
            default: false
            }
        }
    }

    /// Every `@Model` the store owns: the workout/metric time series, the ATP
    /// inputs, the coach-memory rows and the workout library.
    static let schema = Schema([
        WorkoutRecord.self, PerformanceMetricRecord.self,
        ATPConfig.self, ATPEvent.self, ATPWeekOverride.self, FinishedWeekRecord.self,
        ProfileRecord.self, WeeklyStructureRecord.self, PreferencesRecord.self,
        SportProgressRecord.self, FeedbackRecord.self, WorkoutTemplate.self,
    ])

    /// Coalesces change notifications: every mutating method calls this after its
    /// `context.save()`, but a burst within one runloop tick (a sync that ingests
    /// activities + scheduled + metrics in sequence) collapses into a single post.
    private var changePending = false
    /// The threshold resolution behind `performanceHistory()` and whether a write has
    /// happened since it was built.
    var resolved: Resolved?
    var inputsStale = true
    /// Counts the writes that may have moved a threshold.
    private(set) var inputsRevision = 0
    /// The latest `ingest`, for the next to write after it.
    var lastIngest: Task<Void, Never>?
    /// Counts the times everything was deleted: an ingest called before one writes nothing after it.
    private(set) var erasures = 0
    var builtCoachDatabase: (state: StoreState, task: Task<CoachDatabase?, Never>)?
    var builtBikeRaceSpeed: (state: StoreState, speed: BikeRaceSpeed)?
    var builtFitness: (state: StoreState, days: Int, history: PMCResult)?
    var builtRecoveryWeeks: (state: StoreState, weeks: Set<Date>)?
    var builtSeason: (state: StoreState, comparison: SeasonComparison)?
    /// `thresholdInputs: false` is for a write that touches neither a metric nor a
    /// completed workout, so nothing `performanceHistory()` reads.
    func markChanged(thresholdInputs: Bool = true) {
        if thresholdInputs {
            inputsStale = true
            inputsRevision += 1
        }
        postChange()
    }

    /// Whether the stored training load and time in zone were scored against thresholds
    /// the athlete has since changed.
    ///
    /// The threshold a card shows resolves on read and so is right immediately; every
    /// activity's *score* was written at ingest against the thresholds in force then,
    /// and only `rescoreAllActivities` rewrites it. Without a marker that gap is silent
    /// — the value and the load it produced disagree with nothing on screen saying so.
    /// In UserDefaults rather than the store: it describes the store's contents, so the
    /// DB clear that resolves it must not take it along.
    static let historyNeedsRescoreKey = "history_needs_rescore"
    static var historyNeedsRescore: Bool {
        UserDefaults.standard.bool(forKey: historyNeedsRescoreKey)
    }

    /// Re-resolve every estimated threshold, without a store write having happened.
    ///
    /// These values resolve on *read* from two inputs no row records: the calculation
    /// opt-ins, and today's date (the observation window and the staleness a confidence
    /// reports both hang off `.now`). Nothing posts
    /// `trainingDataDidChange` for either, and every surface refreshes only on that —
    /// so a flipped switch and a day passing were both invisible until the next sync
    /// happened to write something.
    func invalidateResolvedValues() {
        resolved = nil
        postChange()
    }

    /// Counts the changes behind `trainingDataDidChange`, so a reader can tell whether a
    /// notification is about data it has already read.
    private(set) var revision = 0

    private func postChange() {
        revision += 1
        guard !changePending else { return }
        changePending = true
        DispatchQueue.main.async { [weak self] in
            self?.changePending = false
            self?.prewarmSeries()
            Perf.event("trainingDataDidChange")
            NotificationCenter.default.post(name: .trainingDataDidChange, object: nil)
        }
    }

    // MARK: - Cross-device dedup
    //
    // The `@Attribute(.unique)` constraints were dropped for CloudKit (which can't
    // enforce them). On a single device the fetch-by-id upsert in every ingest path
    // already prevents duplicates; these passes are the safety net for the duplicates
    // a CloudKit merge of two offline devices can produce. Idempotent — a no-op on a
    // store with none. The per-type passes don't save; the caller's `context.save()`
    // covers them. `deduplicate()` is the standalone entry `settleRemoteChanges()`
    // fires after every CloudKit merge.

    /// Collapse duplicate rows across every model down to one per natural key.
    /// Idempotent; saves, and returns true, only when a duplicate was actually removed.
    /// Change notification is the caller's concern.
    @discardableResult
    func deduplicate() -> Bool {
        let perf = Perf.begin("deduplicate"); defer { Perf.end(perf) }
        dedupeWorkouts()
        dedupe(PerformanceMetricRecord.self) { $0.id }
        dedupe(ATPConfig.self) { $0.id }
        dedupe(ATPEvent.self) { $0.id }
        dedupe(ATPWeekOverride.self) { DateFormatter.ymd.string(from: $0.weekStart) }
        dedupe(FinishedWeekRecord.self, sortBy: [SortDescriptor(\.savedAt)]) { $0.id }
        mergeCoachMemoryRows()
        dedupe(FeedbackRecord.self) { $0.id }
        dedupe(WorkoutTemplate.self) { $0.id }
        guard context.hasChanges else { return false }
        try? context.save()
        return true
    }

    /// Delete all but the first row per natural `key` for a model type. Without `sortBy` the
    /// kept row is arbitrary — fine for the value-equivalent keys (a metric/day, an ATP input); the
    /// coach memory and workouts have merging passes of their own. Does not save.
    func dedupe<T: PersistentModel>(_ type: T.Type, sortBy: [SortDescriptor<T>] = [], key: (T) -> String) {
        let rows = (try? context.fetch(FetchDescriptor<T>(sortBy: sortBy))) ?? []
        guard rows.count > 1 else { return }
        var seen = Set<String>()
        for row in rows where !seen.insert(key(row)).inserted { context.delete(row) }
    }

    /// Collapse duplicate workout rows by identity, not just row id: a CloudKit
    /// merge of two offline devices can hold the same workout under *different*
    /// ids — a local plan next to the `garmin:` mirror another device created
    /// before the merge delivered the local row, or the same completed actuals
    /// folded into two such rows (double-counting the load). Does not save.
    /// `workouts` is every stored row, from a caller that already fetched them.
    func dedupeWorkouts(_ workouts: [WorkoutRecord]? = nil) {
        var rows = workouts ?? (try? context.fetch(FetchDescriptor<WorkoutRecord>())) ?? []
        guard rows.count > 1 else { return }
        // 1) Same row id — a plain CloudKit re-insert.
        rows = collapse(rows) { $0.id }
        // 2) Same Garmin plan — a local plan's pushed workout id vs the `garmin:`
        // mirror row `syncScheduledWorkouts` created while the local row hadn't
        // reached that device yet.
        rows = collapse(rows) {
            $0.externalRefs["garmin"] ?? ($0.isPlanned && $0.source == "garmin" ? Self.rawId($0.id) : nil)
        }
        // 3) Same completed activity on a folded plan AND a standalone row (each
        // side of a cross-device double-ingest). Two *plans* claiming one activity
        // are left to the provider-link correction (`applyProviderCompletions`) —
        // deleting either would drop a real plan.
        var foldedByActual: [String: WorkoutRecord] = [:]
        for row in rows where row.isPlanned && row.isCompleted {
            if let aid = row.externalRefs[Self.completedRefKey] { foldedByActual[aid] = row }
        }
        for row in rows where !row.isPlanned && row.isCompleted {
            if let plan = foldedByActual[row.id] { merge(row, into: plan) }
        }
    }

    /// Delete all but the best row per identity `key`, merging each loser into its
    /// winner; returns the survivors. Rows with a nil key pass through untouched.
    private func collapse(_ rows: [WorkoutRecord], by key: (WorkoutRecord) -> String?) -> [WorkoutRecord] {
        var winners: [String: WorkoutRecord] = [:]
        var keyless: [WorkoutRecord] = []
        for row in rows {
            guard let k = key(row) else { keyless.append(row); continue }
            guard let current = winners[k] else { winners[k] = row; continue }
            let winner = outranks(current, row) ? current : row
            merge(winner === current ? row : current, into: winner)
            winners[k] = winner
        }
        return keyless + winners.values
    }

    /// Fold a losing duplicate onto its winner — external refs it alone carries
    /// plus its completed section if the winner's is absent or unscored (the two
    /// sections describe the same activity, but only one device may have had the
    /// thresholds to score its TL) — then delete it.
    private func merge(_ loser: WorkoutRecord, into winner: WorkoutRecord) {
        for (k, v) in loser.externalRefs where winner.externalRefs[k] == nil {
            winner.setExternalRef(target: k, externalId: v)
        }
        if loser.isCompleted && (!winner.isCompleted || (winner.tss == nil && loser.tss != nil)) {
            if winner.overridesJSON == "{}" { winner.overridesJSON = loser.overridesJSON }
            Self.applyCompleted(CompletedSection(loser), to: winner)
        }
        context.delete(loser)
    }

    /// Winner between two rows for the same workout: the locally-authored row is
    /// authoritative (plan edits and the write-target reconcile key off it), then a
    /// completed section beats a plan-only row, a plan beats neither, then a day of a
    /// series the athlete changed beats the one another device planned anew, then the
    /// richer `detailsJSON` wins.
    private func outranks(_ a: WorkoutRecord, _ b: WorkoutRecord) -> Bool {
        if (a.source == "local") != (b.source == "local") { return a.source == "local" }
        if a.isCompleted != b.isCompleted { return a.isCompleted }
        if a.isPlanned != b.isPlanned { return a.isPlanned }
        let changed = (isChangedSlot(a), isChangedSlot(b))
        if changed.0 != changed.1 { return changed.0 }
        return a.detailsJSON.count >= b.detailsJSON.count
    }

    /// Whether a day of a series was moved or edited: it differs from what its template
    /// and rule plan. One the app lightened is held against the lightened template.
    private func isChangedSlot(_ row: WorkoutRecord) -> Bool {
        guard let slot = Recurrence.slot(ofPlan: row.id), let template = template(id: slot.template) else { return false }
        if slot.day != DateFormatter.ymd.string(from: row.date) || row.deload == .on || row.deload == .off { return true }
        if let rule = Recurrence(json: template.recurrenceJSON), row.plannedStartMinute != rule.startMinute { return true }
        let own = WorkoutPayloadBuilder.workoutData(from: row)
        guard row.deload == .applied else { return WorkoutNormalizer.content(own) != WorkoutNormalizer.content(template.workoutData) }
        let lighter = Deload.apply(to: template.workoutData, family: row.family, thresholds: latestSnapshot())
        return WorkoutNormalizer.content(own, frozen: true) != WorkoutNormalizer.content(lighter, frozen: true)
    }

    /// Delete every stored record — workouts and performance metrics. The
    /// `coach_memory.json` profile/settings are NOT touched; this only clears the
    /// local time-series database.
    func deleteAllData() {
        erasures += 1
        try? context.delete(model: WorkoutRecord.self)
        try? context.delete(model: PerformanceMetricRecord.self)
        try? context.save()
        markChanged()
    }

    /// Erase the training time series, the workout library and the whole ATP for
    /// the in-app "Delete all my data" (Guideline 5.1.1-v). Coach-memory rows are
    /// reset separately via `CoachMemory.reset()`; the CloudKit mirror deletes in step.
    func deleteTrainingAndATP() {
        erasures += 1
        try? context.delete(model: WorkoutRecord.self)
        try? context.delete(model: WorkoutTemplate.self)
        try? context.delete(model: PerformanceMetricRecord.self)
        try? context.delete(model: ATPConfig.self)
        try? context.delete(model: ATPEvent.self)
        try? context.delete(model: ATPWeekOverride.self)
        try? context.delete(model: FinishedWeekRecord.self)
        try? context.save()
        markChanged()
    }

    /// Delete every stored historical performance metric (FTP, VO2max,
    /// thresholds, zones, weight — `MetricKeys.performance`), leaving daily
    /// wellness metrics and workouts intact. Dev action for clearing
    /// noisy/incorrect backfilled performance history.
    func deletePerformanceMetrics() {
        let all = (try? context.fetch(FetchDescriptor<PerformanceMetricRecord>())) ?? []
        let stale = all.filter { MetricKeys.performance.contains($0.metricKey) }
        guard !stale.isEmpty else { return }
        for r in stale { context.delete(r) }
        try? context.save()
        markChanged()
    }

    /// Drop every stored reading of one metric key.
    ///
    /// Needed because a *setting* synced as a dated observation can never be
    /// corrected in place: each sync stamps today, so a wrong value stays on the
    /// dates it was written and no resync rewrites it. Returns how many rows went.
    @discardableResult
    func deleteMetricSeries(_ key: String) -> Int {
        let rows = (try? context.fetch(FetchDescriptor<PerformanceMetricRecord>(
            predicate: #Predicate { $0.metricKey == key }))) ?? []
        guard !rows.isEmpty else { return 0 }
        for r in rows { context.delete(r) }
        try? context.save()
        markChanged()
        return rows.count
    }

    /// One-time translation of rows written before the planned/actual/override
    /// layers existed: give every plan its own `plannedDate`/`plannedStartMinute`,
    /// move every completed row's `date`/`startMinute` to the activity's real start
    /// (recovered from the source record in `detailsJSON` — a folded plan otherwise
    /// sits on the planned day, not the day the workout was done), and lift the
    /// athlete-edit keys into the override layer. Safe to re-run (e.g. on a second
    /// device whose CloudKit mirror already carries migrated rows): the planned
    /// slot is only filled when absent and the completed part is idempotent.
    func migrateWorkoutLayersIfNeeded() {
        let flag = "workout_layers_migrated"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        let rows = (try? context.fetch(FetchDescriptor<WorkoutRecord>())) ?? []
        for r in rows {
            if r.isPlanned && r.plannedDate == nil {
                r.plannedDate = Calendar.current.startOfDay(for: r.date)
                r.plannedStartMinute = r.startMinute
            }
            guard r.isCompleted, let details = r.detailsJSON.jsonObject else { continue }
            if let ymd = details["date"] as? String, let actual = DateFormatter.ymd.date(from: ymd) {
                r.date = actual
            }
            if let minute = WorkoutRecord.clockMinute(fromDetails: r.detailsJSON) {
                r.startMinute = minute
            }
            if r.overridesJSON == "{}" {
                let edits = details.filter { $0.key == "manual_distance_m" || $0.key == "manual_name" }
                if !edits.isEmpty { r.overridesJSON = Self.jsonString(edits) ?? "{}" }
            }
        }
        if !rows.isEmpty {
            try? context.save()
            markChanged()
        }
        UserDefaults.standard.set(true, forKey: flag)
    }
}

extension PersistentModel {
    /// Writes only a changed value: any write is saved, exported to iCloud and makes every
    /// screen reload.
    func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<Self, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}
