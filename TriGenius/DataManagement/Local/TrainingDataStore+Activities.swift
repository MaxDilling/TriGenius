import Foundation
import SwiftData

extension TrainingDataStore {
    // MARK: - Completed activities

    /// Upsert a batch of completed activities (insert new, update existing by id),
    /// scoring each one's TSS + effective distance here — the single place it
    /// happens, so every data source gets consistent TSS without knowing about it.
    /// Each activity is scored against `snapshot(asOf: a.date)`, i.e. the thresholds
    /// current on its own date.
    ///
    /// When an open plan's completion link (`externalRefs["completed"]`, set from
    /// the provider's calendar or a manual link) names an activity, the completed
    /// section is folded INTO that plan row (TrainingPeaks-style planned+actual on
    /// one row) and no separate activity row is inserted, so the load is never
    /// double-counted. The explicit link is the *only* pairing — there is no
    /// date/sport matching.
    ///
    /// The streams are evaluated off the main actor (`EvaluatedActivity`), which reads
    /// nothing but the activities themselves; rows are looked up only after that wait and
    /// after every pause between two slices, since the athlete, another sync or an iCloud
    /// import may change any of them meanwhile. Passes write in the order they were called,
    /// or an older reading could overwrite a newer one.
    /// `planId` is linked to the activity in the same pass (`saveLiveStrength`). A sync
    /// passes the `erasures` it started with: what it read before one is not written after it.
    func ingest(_ activities: [IngestedActivity], completing planId: String? = nil, unlessErasedSince started: Int? = nil) async {
        guard !activities.isEmpty else { return }
        let earlier = lastIngest
        let erasures = started ?? erasures
        let pass = Task {
            let evaluated = await Task.detached { activities.map(EvaluatedActivity.init) }.value
            await earlier?.value
            if let planId { setExternalRef(id: planId, target: Self.completedRefKey, externalId: activities[0].id) }
            await write(evaluated, unlessErasedSince: erasures)
        }
        lastIngest = pass
        await pass.value
    }

    /// Activities written without a pause: the main actor is held for one slice at a time.
    private static let ingestSlice = 25

    private func write(_ activities: [EvaluatedActivity], unlessErasedSince erasures: Int) async {
        let perf = Perf.begin("ingest", "\(activities.count)"); defer { Perf.end(perf) }
        var scoring: (history: PerformanceHistory, settings: Key, revision: Int)?
        for start in stride(from: 0, to: activities.count, by: Self.ingestSlice) {
            if start > 0 { await Task.yield() }
            guard erasures == self.erasures else { return }
            // Every row once for the whole slice: thresholds, plan links and dedup all read
            // them, and materializing the table is what an ingest costs.
            let rows = (try? context.fetch(FetchDescriptor<WorkoutRecord>())) ?? []
            // The LTHR estimate reads its sustained efforts out of the stored rows, so a
            // pass that rewrites those rows would score itself against the evidence it is
            // replacing — and a full re-sync, which rewrites everything, against none at
            // all. Reading the batch's evidence first and resolving the thresholds with it
            // makes the pass self-consistent: no re-score afterwards to get the same answer.
            // One resolution serves the pass, unless a threshold may have changed in a pause.
            if scoring.map({ $0.settings != resolvedUnder() || $0.revision != inputsRevision }) ?? true {
                let ahead = Self.kept(activities[start...]).map(\.evidence)
                scoring = (performanceHistory(adding: ahead, workouts: rows), resolvedUnder(), inputsRevision)
            }
            guard let history = scoring?.history else { return }
            write(Self.kept(activities[start...].prefix(Self.ingestSlice)), rows: rows, history: history)
            inputsStale = true
        }
        markChanged()
    }

    /// Without the workouts the athlete blacklisted: they never get a row, so they stay
    /// gone from every surface.
    private static func kept(_ activities: ArraySlice<EvaluatedActivity>) -> [EvaluatedActivity] {
        let ignored = IgnoredWorkouts.ids
        return activities.filter { !ignored.contains($0.source.id) }
    }

    private func write(_ activities: [EvaluatedActivity], rows: [WorkoutRecord], history: PerformanceHistory) {
        var rows = rows
        var byId = Dictionary(grouping: rows, by: \.id)
        // Plans keyed by their completion link: a folded plan refreshes its actuals
        // in place on re-sync; an open plan absorbs the linked activity when it
        // arrives. `externalRefs` is JSON-decoded, so it can't sit in a
        // `#Predicate` — one decode pass serves the whole batch.
        var foldedPlans: [String: WorkoutRecord] = [:]
        var linkedOpenPlans: [String: WorkoutRecord] = [:]
        for plan in rows where plan.isPlanned {
            guard let aid = plan.externalRefs[Self.completedRefKey] else { continue }
            if plan.isCompleted { foldedPlans[aid] = plan } else { linkedOpenPlans[aid] = plan }
        }
        for evaluated in activities {
            let a = evaluated.source
            let scored = Self.score(evaluated, history: history)
            let id = a.id
            let record: WorkoutRecord
            // 1) Already folded into a completed plan (its actuals live on the plan
            // row, keyed by `completedRef` — not by this id) → refresh that plan in
            // place and drop any stray standalone with this id, never re-insert.
            if let plan = foldedPlans[id] {
                record = plan
                if let stray = byId[id]?.first(where: { !$0.isPlanned }) {
                    context.delete(stray)
                    rows.removeAll { $0 === stray }
                    byId[id]?.removeAll { $0 === stray }
                }
            // 2) An existing row already keyed by this activity id → update in place.
            } else if let existing = byId[id]?.first {
                record = existing
            // 3) An open plan whose completion link names this activity → fold in.
            } else if let plan = linkedOpenPlans[id] {
                record = plan
            // 4) Else a fresh completed-only row.
            } else {
                record = WorkoutRecord(id: a.id, source: a.source, date: a.date, sport: a.sport, name: a.name)
                context.insert(record)
                rows.append(record)
                byId[id] = [record]
            }
            Self.applyCompleted(CompletedSection(a, scored: scored), to: record)
            applyOverrides(record, history: history)
        }
        dedupeWorkouts(rows)
        try? context.save()
    }

    /// A row's completed section as one value — the single field list every writer
    /// (DTO ingest, fold, dedupe merge) copies, so the copies can never drift.
    struct CompletedSection {
        let source: String, date: Date, startMinute: Int?, sport: String, name: String
        let durationMinutes: Double, distanceKm: Double
        let tss: Double?, tssBasis: String?
        let detailsJSON: String, powerCurveJSON: String, paceCurveJSON: String
        let streamsData: Data, zoneHistogramData: Data
        let segmentsJSON: String
        let steadyHR20: Double, peakHR: Double
        let paceHRProfileJSON: String
        let submaxProfileJSON: String
        let wPrimeFloorsJSON: String
        let ingestVersion: Int

        init(_ a: IngestedActivity, scored: ScoredActivity) {
            source = a.source; date = a.date
            startMinute = WorkoutRecord.clockMinute(fromDetails: scored.detailsJSON)
            sport = a.sport; name = a.name
            durationMinutes = a.durationMinutes; distanceKm = scored.distanceKm
            tss = scored.tss; tssBasis = scored.basis
            detailsJSON = scored.detailsJSON; powerCurveJSON = a.powerCurveJSON; paceCurveJSON = a.paceCurveJSON
            streamsData = a.streamsData; zoneHistogramData = scored.zoneHistogramData
            segmentsJSON = scored.segmentsJSON
            steadyHR20 = scored.steadyHR20; peakHR = scored.peakHR
            paceHRProfileJSON = scored.paceHRProfileJSON
            submaxProfileJSON = scored.submaxProfileJSON
            wPrimeFloorsJSON = scored.wPrimeFloorsJSON
            ingestVersion = a.ingestVersion
        }

        init(_ r: WorkoutRecord) {
            source = r.source; date = r.date; startMinute = r.startMinute
            sport = r.sport; name = r.name
            durationMinutes = r.durationMinutes; distanceKm = r.distanceKm
            tss = r.tss; tssBasis = r.tssBasis
            detailsJSON = r.detailsJSON; powerCurveJSON = r.powerCurveJSON; paceCurveJSON = r.paceCurveJSON
            streamsData = r.streamsData; zoneHistogramData = r.zoneHistogramData
            segmentsJSON = r.segmentsJSON
            steadyHR20 = r.steadyHR20; peakHR = r.peakHR
            paceHRProfileJSON = r.paceHRProfileJSON
            submaxProfileJSON = r.submaxProfileJSON
            wPrimeFloorsJSON = r.wPrimeFloorsJSON
            ingestVersion = r.ingestVersion
        }
    }

    /// Write `c` onto `record` — the only place a completed section lands on a row.
    /// The actual date/start time always win, so a plan done a day early or late
    /// shows on the day it was actually done (the planned slot survives in
    /// `plannedDate`/`plannedStartMinute`). A plan keeps its user-authored
    /// source/sport/name; athlete edits are re-applied afterwards by
    /// `applyOverrides`.
    static func applyCompleted(_ c: CompletedSection, to record: WorkoutRecord) {
        if !record.isPlanned {
            record.source = c.source
            record.sport = c.sport
            record.name = c.name
        }
        record.isCompleted = true
        record.date = c.date
        record.startMinute = c.startMinute ?? record.startMinute
        record.durationMinutes = c.durationMinutes
        record.distanceKm = c.distanceKm
        record.tss = c.tss
        record.tssBasis = c.tssBasis
        record.detailsJSON = c.detailsJSON
        record.powerCurveJSON = c.powerCurveJSON
        record.paceCurveJSON = c.paceCurveJSON
        record.streamsData = c.streamsData
        record.zoneHistogramData = c.zoneHistogramData
        record.segmentsJSON = c.segmentsJSON
        StreamCaches.invalidate(record.id)
        record.submaxProfileJSON = c.submaxProfileJSON
        record.wPrimeFloorsJSON = c.wPrimeFloorsJSON
        record.steadyHR20 = c.steadyHR20
        record.peakHR = c.peakHR
        record.paceHRProfileJSON = c.paceHRProfileJSON
        record.ingestVersion = c.ingestVersion
    }

    /// Re-materialize the athlete's stored edits (`overridesJSON`) onto a freshly
    /// written completed section — the durable half of every manual correction, so
    /// a resync can rewrite the source data blindly without losing them. A name
    /// override lands on `name`; a distance override re-scores distance + TSS; the
    /// athlete's TSS replaces either score.
    private func applyOverrides(_ r: WorkoutRecord, history: PerformanceHistory) {
        defer { Self.applyManualTSS(r) }
        guard r.overridesJSON != "{}",
              let ov = r.overridesJSON.jsonObject, !ov.isEmpty,
              var details = r.detailsJSON.jsonObject else { return }
        // A multisport session's distance and TSS are its legs' sums; its parent scores nothing.
        let distance = r.segmentsJSON.isEmpty ? ov[Self.manualDistanceKey] : nil
        for (k, v) in ov where k != Self.manualTSSKey && k != Self.manualDistanceKey { details[k] = v }
        if let name = ov["manual_name"] as? String { r.name = name }
        if let distance {
            details[Self.manualDistanceKey] = distance
            let (km, tss, basis) = TSSScoring.score(&details, snapshot: history.snapshot(
                asOf: r.date, resolving: PerformanceHistory.scoringKeys(sport: r.sport, multisport: false)),
                                                    zoneSamples: ZoneHistogram.decode(r.zoneHistogramData) ?? [:])
            r.distanceKm = km
            r.tss = tss
            r.tssBasis = basis
        }
        r.detailsJSON = Self.jsonString(details) ?? r.detailsJSON
    }

    private static let manualTSSKey = "manual_tss"
    private static let manualDistanceKey = "manual_distance_m"

    /// Put the athlete's own TSS over the computed one. Every path that scores a row has
    /// to end here, or a re-sync or recompute erases it.
    static func applyManualTSS(_ r: WorkoutRecord) {
        guard r.overridesJSON != "{}",
              let tss = Coerce.double(r.overridesJSON.jsonObject?[manualTSSKey]) else { return }
        r.tss = tss
        r.tssBasis = TSSCalculator.Basis.entered.label
        guard !r.segmentsJSON.isEmpty else { return }
        var segments = WorkoutSegments.decode(r.segmentsJSON)
        TSSScoring.distribute(tss, over: &segments)
        r.segmentsJSON = WorkoutSegments.encode(segments)
    }

    /// `externalRefs` key holding the completed activity a plan was linked to
    /// (the full stored id, e.g. `garmin:12345`). Kept separate from the write-target
    /// keys (`garmin`/`appleWatch`) so a provider's plan id is never clobbered.
    nonisolated static let completedRefKey = "completed"

    /// Strip the source prefix from a stored id (`garmin:123` → `123`).
    static func rawId(_ id: String) -> String {
        guard let colon = id.firstIndex(of: ":") else { return id }
        return String(id[id.index(after: colon)...])
    }

    /// An incoming activity with everything its streams give without a threshold: what the
    /// estimates read, and the forms it is stored in.
    nonisolated struct EvaluatedActivity: Sendable {
        let source: IngestedActivity
        let evidence: PerformanceHistory.ActivityEvidence
        let paceHRProfileJSON, submaxProfileJSON, wPrimeFloorsJSON: String
        let zoneHistogram: Data
        let legZoneHistograms: [String: Data]

        init(_ activity: IngestedActivity) {
            source = activity
            evidence = TrainingDataStore.evidence(activity)
            paceHRProfileJSON = LTPaceEstimate.encode(evidence.paceProfile)
            submaxProfileJSON = VO2maxEstimate.encode(evidence.submaxProfile)
            wPrimeFloorsJSON = CriticalPowerEstimate.encode(evidence.wPrimeFloors)
            zoneHistogram = ZoneHistogram.encode(activity.zoneSamples)
            legZoneHistograms = activity.legZoneSamples.mapValues(ZoneHistogram.encode)
        }
    }

    struct ScoredActivity {
        let tss: Double?, distanceKm: Double, detailsJSON: String, basis: String?
        var segmentsJSON: String = ""
        var steadyHR20: Double = 0
        var peakHR: Double = 0
        var paceHRProfileJSON: String = ""
        var submaxProfileJSON: String = ""
        var wPrimeFloorsJSON: String = ""
        var zoneHistogramData: Data = Data()
    }

    /// The threshold evidence one incoming activity carries (`LTHREstimate`,
    /// `LTPaceEstimate`), read here rather than in any source: the HR and
    /// grade-adjusted pace streams the sources already shape for zone bucketing are
    /// the same input. One unit per scored effort — legs are separate efforts, and
    /// concatenating them would let a 20-minute window straddle a transition, or pair
    /// a bike heart rate with a run pace.
    private nonisolated static func evidence(_ a: IngestedActivity) -> PerformanceHistory.ActivityEvidence {
        let units = a.zoneSamples.isEmpty ? Array(a.legZoneSamples.values) : [a.zoneSamples]
        let hrStreams = units.compactMap { $0[.heartRate] }
        // Only a unit carrying BOTH streams can be paired; `ZoneMetric.pace` exists
        // for runs alone, so this is empty for every other sport.
        var profile: [Int: Double] = [:]
        for unit in units {
            guard let pace = unit[.pace], let hr = unit[.heartRate] else { continue }
            for (bpm, speed) in LTPaceEstimate.profile(gradeAdjustedSpeed: pace, heartRate: hr)
            where speed > profile[bpm] ?? 0 {
                profile[bpm] = speed
            }
        }
        var submax: [Int: (watts: Double, hr: Double)] = [:]
        for unit in units {
            guard let power = unit[.power], let hr = unit[.heartRate] else { continue }
            for (seconds, pair) in VO2maxEstimate.profile(power: power, heartRate: hr)
            where pair.watts > submax[seconds]?.watts ?? 0 {
                submax[seconds] = pair
            }
        }
        return .init(id: a.id, date: a.date,
                     steadyHR20: hrStreams.compactMap(LTHREstimate.steadyWindow).max() ?? 0,
                     peakHR: hrStreams.flatMap { $0.map(\.value) }.max() ?? 0,
                     paceProfile: profile, submaxProfile: submax,
                     wPrimeFloors: wPrimeFloors(sport: a.sport, segmentsJSON: a.segmentsJSON,
                                                streamsData: a.streamsData),
                     family: SportFamily(sportKey: a.sport))
    }

    /// The W′ floors of a single-sport ride, from the 1 Hz power stream it is stored with —
    /// the one input both ingest and *Recompute history* have. A multisport leg is left
    /// out: its sport is not on the row, and a run leg's running power is not a bike's.
    nonisolated static func wPrimeFloors(sport: String, segmentsJSON: String,
                                                 streamsData: Data) -> [Double] {
        guard segmentsJSON.isEmpty, SportFamily(sportKey: sport) == .bike,
              let power = WorkoutStreams.decode(streamsData)?[.power] else { return [] }
        return CriticalPowerEstimate.floors(power: power)
    }

    /// Score one incoming activity against the thresholds current on its date.
    /// A multisport activity is scored per leg and summed — its parent details
    /// carry no per-discipline data, so only the legs are scorable.
    private static func score(_ evaluated: EvaluatedActivity, history: PerformanceHistory) -> ScoredActivity {
        let (a, hr) = (evaluated.source, evaluated.evidence)
        let snapshot = history.snapshot(asOf: a.date, resolving: PerformanceHistory.scoringKeys(
            sport: a.sport, multisport: !a.segmentsJSON.isEmpty))
        if !a.segmentsJSON.isEmpty {
            var segments = WorkoutSegments.decode(a.segmentsJSON)
            for i in segments.indices {
                guard let histogram = segments[i].sourceId.flatMap({ evaluated.legZoneHistograms[$0] }) else { continue }
                segments[i].zoneHistogramData = histogram
            }
            let (km, tss, basis) = TSSScoring.scoreSegments(&segments, snapshot: snapshot,
                                                           zoneSamples: a.legZoneSamples)
            return ScoredActivity(tss: tss, distanceKm: km, detailsJSON: a.detailsJSON,
                                  basis: basis, segmentsJSON: WorkoutSegments.encode(segments),
                                  steadyHR20: hr.steadyHR20, peakHR: hr.peakHR,
                                  paceHRProfileJSON: evaluated.paceHRProfileJSON,
                                  submaxProfileJSON: evaluated.submaxProfileJSON)
        }
        guard var details = a.detailsJSON.jsonObject else {
            return ScoredActivity(tss: nil, distanceKm: a.distanceKm, detailsJSON: a.detailsJSON,
                                  basis: nil, steadyHR20: hr.steadyHR20, peakHR: hr.peakHR,
                                  paceHRProfileJSON: evaluated.paceHRProfileJSON,
                                  submaxProfileJSON: evaluated.submaxProfileJSON,
                                  wPrimeFloorsJSON: evaluated.wPrimeFloorsJSON)
        }
        let (km, tss, basis) = TSSScoring.score(&details, snapshot: snapshot,
                                                zoneSamples: a.zoneSamples)
        return ScoredActivity(tss: tss, distanceKm: km,
                              detailsJSON: jsonString(details) ?? a.detailsJSON, basis: basis,
                              steadyHR20: hr.steadyHR20, peakHR: hr.peakHR,
                              paceHRProfileJSON: evaluated.paceHRProfileJSON,
                              submaxProfileJSON: evaluated.submaxProfileJSON,
                              wPrimeFloorsJSON: evaluated.wPrimeFloorsJSON,
                              zoneHistogramData: evaluated.zoneHistogram)
    }

    /// The rows holding an activity of `source` written below `version`, oldest
    /// first, each with its provider activity id (`garmin:123`) — a folded plan is
    /// keyed by the plan id and carries the activity's in `externalRefs`.
    private func completedActivities(of source: String, below version: Int = .max)
        -> [(record: WorkoutRecord, activityId: String)] {
        let prefix = source + ":"
        let rows = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate {
                $0.isCompleted && $0.ingestVersion < version && ($0.source == source || $0.isPlanned)
            },
            sortBy: [SortDescriptor(\.date)]))) ?? []
        return rows.compactMap { r in
            let id = r.isPlanned ? r.externalRefs[Self.completedRefKey] : r.id
            return id.flatMap { $0.hasPrefix(prefix) ? (r, $0) : nil }
        }
    }

    /// Which of `ids` a sync of `source` has to fetch: those not stored yet or
    /// stored below `version`. The athlete's ignored workouts never are — `ingest`
    /// would drop them anyway.
    func idsNeedingFetch(_ ids: Set<String>, source: String, version: Int) -> Set<String> {
        let current = completedActivities(of: source)
            .filter { $0.record.ingestVersion >= version }.map(\.activityId)
        return ids.subtracting(current).subtracting(IgnoredWorkouts.ids)
    }

    /// The day of the oldest `source` activity stored below `version` — how far back
    /// a sync has to reach to bring every row up to date. Nil when none is outdated.
    func oldestOutdatedActivity(source: String, version: Int) -> Date? {
        completedActivities(of: source, below: version).first?.record.date
    }

    /// Remove everything `source` synced: its activities, with the athlete's edits
    /// on them, and its metrics. A plan keeps its completion link, so the re-import
    /// folds the activity back in; plans and manual metrics stay.
    func deleteSourceData(_ source: String) {
        for (r, _) in completedActivities(of: source) {
            StreamCaches.invalidate(r.id)
            if r.isPlanned { Self.clearCompleted(r) } else { context.delete(r) }
        }
        for m in (try? context.fetch(FetchDescriptor<PerformanceMetricRecord>(
            predicate: #Predicate { $0.source == source }))) ?? [] {
            context.delete(m)
        }
        try? context.save()
        markChanged()
    }

    /// Manually override one completed activity's distance (km). The edit lives in
    /// the override layer (survives any resync) and recomputes distance + TSS. A multisport
    /// session takes none: one total has no share per discipline.
    func overrideDistance(activityId: String, distanceKm: Double) {
        guard let r = activity(id: activityId), r.segmentsJSON.isEmpty else { return }
        setOverrides([Self.manualDistanceKey: distanceKm * 1000], on: r)
    }

    /// Re-run TSS + effective-distance scoring on the stored details against the
    /// thresholds current on the activity's date — no refetch, so already-fetched
    /// data picks up algorithm/threshold changes.
    func rescoreActivity(id: String) {
        guard let r = activity(id: id) else { return }
        Self.rescore(r, history: performanceHistory())
        try? context.save()
        markChanged()
    }

    /// The range an entered TSS is accepted in.
    static let enteredTSSRange = 0.0...2000

    /// Replace a completed workout's computed TSS with the athlete's own number, or go back
    /// to the computed one with nil. False for a strength session with recorded sets: it
    /// counts in points, so there is no TSS to replace.
    @discardableResult
    func overrideTSS(activityId: String, tss: Double?) -> Bool {
        guard let r = activity(id: activityId), r.recordedSets.isEmpty else { return false }
        var ov = r.overridesJSON.jsonObject ?? [:]
        ov[Self.manualTSSKey] = tss
        r.overridesJSON = Self.jsonString(ov) ?? r.overridesJSON
        // From the computed score up: the legs' split starts from their own scores.
        Self.rescore(r, history: performanceHistory())
        try? context.save()
        markChanged()
        return true
    }

    /// Rename one completed activity. The name outranks the source's on every
    /// re-sync and refetch (override layer).
    func renameActivity(id: String, name: String) {
        guard let r = activity(id: id) else { return }
        setOverrides(["manual_name": name], on: r)
    }

    /// Replace one completed strength session's recorded sets with the athlete's
    /// corrected list (`StrengthSets.entries`). Outranks the source's sets on
    /// every re-sync (override layer); nothing goes back to the watch's account.
    func overrideStrengthSets(activityId: String, exercises: [[String: Any]]) {
        guard let r = activity(id: activityId) else { return }
        setOverrides(["strength": ["exercises": exercises]], on: r)
    }

    /// Record the athlete's subjective feedback (feel 1–5, RPE 1–10, free-text
    /// note) on a completed activity. Matches the stored id or a source-prefixed
    /// variant of the raw provider id. Returns false when no matching completed
    /// workout exists. `clearing` names the keys (`feel`, `rpe`) to delete from both
    /// the override layer and the completed section; a value the source supplies
    /// returns with its next re-fetch.
    func setWorkoutFeedback(activityId: String, feel: Int?, rpe: Int?, note: String?,
                            clearing: [String] = []) -> Bool {
        let candidates = [activityId, "garmin:\(activityId)", "healthkit:\(activityId)", "local:\(activityId)"]
        guard let r = (try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { candidates.contains($0.id) && $0.isCompleted })))?.first
        else { return false }
        var edits: [String: Any] = [:]
        if let feel { edits["feel"] = feel }
        if let rpe { edits["rpe"] = rpe }
        if let note { edits["notes"] = note }
        if !clearing.isEmpty, var details = r.detailsJSON.jsonObject {
            var ov = r.overridesJSON.jsonObject ?? [:]
            for key in clearing { ov[key] = nil; details[key] = nil }
            r.overridesJSON = Self.jsonString(ov) ?? r.overridesJSON
            r.detailsJSON = Self.jsonString(details) ?? r.detailsJSON
        }
        setOverrides(edits, on: r)
        return true
    }

    /// Merge athlete edits into a row's override layer and re-materialize them
    /// onto the completed section.
    private func setOverrides(_ edits: [String: Any], on r: WorkoutRecord) {
        var ov = r.overridesJSON.jsonObject ?? [:]
        for (k, v) in edits { ov[k] = v }
        r.overridesJSON = Self.jsonString(ov) ?? r.overridesJSON
        applyOverrides(r, history: performanceHistory())
        try? context.save()
        markChanged()
    }

    static func jsonString(_ obj: [String: Any]) -> String? {
        (try? JSONSerialization.data(withJSONObject: obj)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The ids of `source`'s standalone completed activities on/after `from`. Plan rows,
    /// even folded ones, are left out.
    func completedOnlyIds(source: String, from: Date) -> Set<String> {
        Set(((try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.source == source && $0.date >= from && $0.isCompleted && !$0.isPlanned }
        ))) ?? []).map(\.id))
    }

    /// Delete the standalone completed activities among `ids`: what a source no longer
    /// returns. Plan rows, even folded ones, are untouched.
    func deleteCompletedOnly(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let stale = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { ids.contains($0.id) && $0.isCompleted && !$0.isPlanned }))) ?? []
        guard !stale.isEmpty else { return }
        for r in stale { context.delete(r) }
        try? context.save()
        markChanged()
    }

    /// The weight the athlete last prescribed for this exercise, from the most
    /// recent planned strength session that used it. The athlete's own last
    /// working weight is the only honest starting point — there is no max test.
    func lastPlannedWeightKg(exerciseId: String) -> Double? {
        for plan in strengthRecords(to: .now) where plan.isPlanned && plan.deload != .applied {
            guard let steps = WorkoutPayloadBuilder.parseSteps(plan.stepsJSON) else { continue }
            if let kg = Self.plannedWeight(in: steps, exerciseId: exerciseId) { return kg }
        }
        return nil
    }

    /// Each exercise's sets in its latest `count` completed sessions of the last
    /// `StrengthProgression.historyDays`, latest first — what was lifted, matched
    /// on the key plan and record share (`SetRow.garminKey`) — with each session's
    /// date and RPE. A key not recorded in that time is absent. A lightened session
    /// counts only with `deloads`: its sets and weights say nothing about progress.
    func recentSessions(keys: Set<String>, count: Int, deloads: Bool = false) -> [String: [StrengthProgression.Session]] {
        var out: [String: [StrengthProgression.Session]] = [:]
        for record in strengthRecords(to: .now) where record.isCompleted && (deloads || record.deload != .applied) {
            let details = record.detailsJSON.jsonObject
            let entries = (details?["strength"] as? [String: Any])?["exercises"] as? [[String: Any]]
            let rows = StrengthSets.rows(performed: entries ?? [])
            for key in keys where out[key, default: []].count < count {
                let sets = rows.filter { $0.garminKey == key }
                if !sets.isEmpty { out[key, default: []].append(.init(date: record.date, sets: sets, rpe: Coerce.int(details?["rpe"]))) }
            }
            if keys.allSatisfy({ out[$0, default: []].count == count }) { break }
        }
        return out
    }

    /// `steps` with every auto-load exercise's weight set from its last sessions
    /// (`StrengthProgression`).
    func progressing(_ steps: [[String: Any]]) -> [[String: Any]] {
        let keys = StrengthProgression.autoKeys(steps)
        guard !keys.isEmpty else { return steps }
        let recent = recentSessions(keys: keys, count: StrengthProgression.sessionsConsidered)
        return StrengthProgression.progressing(steps) { recent[$0] ?? [] }
    }

    /// The latest session that has this exercise.
    func lastSession(key: String) -> StrengthProgression.Session? {
        recentSessions(keys: [key], count: 1)[key]?.first
    }

    /// Where a new prescription of `exercise` starts: the heaviest set the athlete
    /// last lifted on it, else the weight they last planned. Nil = bodyweight.
    func startingWeightKg(for exercise: Exercise) -> Double? {
        lastSession(key: exercise.historyKey)?.sets.compactMap(\.weightKg).max() ?? lastPlannedWeightKg(exerciseId: exercise.id)
    }

    /// Depth-first through circuits: the first set of the named exercise that
    /// carries a weight (a bodyweight prescription deliberately reports none).
    private static func plannedWeight(in steps: [[String: Any]], exerciseId: String) -> Double? {
        for step in steps {
            if let children = step["repeat_steps"] as? [[String: Any]],
               let kg = plannedWeight(in: children, exerciseId: exerciseId) { return kg }
            guard step["exercise_id"] as? String == exerciseId,
                  let sets = step["sets"] as? [[String: Any]] else { continue }
            if let kg = sets.compactMap({ Coerce.double($0["weight_kg"]) }).first(where: { $0 != 0 }) { return kg }
        }
        return nil
    }

    /// Completed activities on/after `since` (or all), newest first.
    func activities(since: Date? = nil) -> [WorkoutRecord] {
        var descriptor = FetchDescriptor<WorkoutRecord>(
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        if let since {
            descriptor.predicate = #Predicate { $0.isCompleted && $0.date >= since }
        } else {
            descriptor.predicate = #Predicate { $0.isCompleted }
        }
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Completed activities within `[from, to]` (start-of-day inclusive), newest first.
    func activities(from: Date, to: Date) -> [WorkoutRecord] {
        let cal = Calendar.current
        let lo = cal.startOfDay(for: from)
        let hi = cal.startOfDay(for: to)
        let descriptor = FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isCompleted && $0.date >= lo && $0.date <= hi },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// The fastest time per running distance within `[from, to]`, multisport run legs
    /// included. Fetches only the columns it reads, never the streams.
    func paceCurve(from: Date?, to: Date) -> PaceCurve.Curve {
        PaceCurve.aggregate(paceRuns(from: from, to: to))
    }

    /// The same over the pace each run would have been on the flat, from its elevation
    /// profile. A run whose recording can't vouch for its times has none here either.
    func gradeAdjustedPaceCurve(from: Date?, to: Date) async -> PaceCurve.Curve {
        let runs = paceRuns(from: from, to: to)
        let adjusted = await StreamCache.gradeAdjustedPace.values(of: runs.filter { $0.efforts?.best.isEmpty == false }.map(\.id))
        return PaceCurve.aggregate(runs.map { run in
            guard let efforts = adjusted[run.id] else { return run }
            return PaceCurve.Run(id: run.id, name: run.name, date: run.date, source: run.source, efforts: efforts)
        })
    }

    private func paceRuns(from: Date?, to: Date) -> [PaceCurve.Run] {
        let start = from.map(Calendar.current.startOfDay) ?? .distantPast
        var descriptor = FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isCompleted && $0.date >= start && $0.date <= to },
            sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.propertiesToFetch = [\.id, \.date, \.sport, \.name, \.externalRefsJSON,
                                        \.paceCurveJSON, \.segmentsJSON]
        return ((try? context.fetch(descriptor)) ?? []).compactMap { r in
            let efforts = PaceCurve.decode(r.paceCurveJSON)
            guard efforts != nil || r.sportContributions.contains(where: { $0.family == .run }) else { return nil }
            let source = r.completedActivityId.prefix { $0 != ":" }
            return PaceCurve.Run(id: r.id, name: r.name, date: r.date,
                                 source: DataSource(storedSource: String(source)), efforts: efforts)
        }
    }

    /// The day of the oldest completed workout.
    var firstWorkoutDate: Date? {
        var descriptor = FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isCompleted }, sortBy: [SortDescriptor(\.date)])
        descriptor.fetchLimit = 1
        descriptor.propertiesToFetch = [\.date]
        return (try? context.fetch(descriptor))?.first?.date
    }

    /// Every completed activity as an activity-list row, newest first, or only those from
    /// `since` on or with `ids`. Fetches only the columns a row needs, never the streams or curves.
    func activityListItems(ids: [String]? = nil, since: Date = .distantPast) -> [ActivityListItem] {
        var descriptor = FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isCompleted && $0.date >= since })
        if let ids { descriptor.predicate = #Predicate { $0.isCompleted && ids.contains($0.id) } }
        descriptor.propertiesToFetch = [\.id, \.date, \.startMinute, \.sport, \.name,
                                        \.durationMinutes, \.distanceKm, \.tss, \.tssBasis, \.segmentsJSON]
        let strength = performedStrength(from: since)
        return ((try? context.fetch(descriptor)) ?? [])
            .map { ActivityListItem($0, strengthSets: strength[$0.persistentModelID]?.sets) }
            .sorted { $0.start > $1.start }
    }

    /// The calendar's list: every completed workout and every open plan, newest first.
    func workoutListItems() -> [ActivityListItem] {
        let perf = Perf.begin("workoutListItems"); defer { Perf.end(perf) }
        let recovery = recoveryWeeks(), thresholds = latestSnapshot()
        let plans = openScheduledWorkouts(from: .distantPast, to: .distantFuture)
            .map { ActivityListItem(plan: $0, recovery: recovery, thresholds: thresholds) }
        return (activityListItems() + plans).sorted { $0.start > $1.start }
    }

    /// Every completed workout since `since` with its stored details, for the season page.
    func seasonWorkouts(since: Date) -> [SeasonWorkout] {
        let perf = Perf.begin("seasonWorkouts"); defer { Perf.end(perf) }
        var descriptor = FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isCompleted && $0.date >= since })
        descriptor.propertiesToFetch = [\.id, \.externalRefsJSON, \.date, \.startMinute, \.sport, \.durationMinutes, \.tss, \.tssBasis,
                                        \.detailsJSON, \.segmentsJSON, \.zoneHistogramData]
        return ((try? context.fetch(descriptor)) ?? []).map { r in
            let strengthPoints = r.family == .strength ? r.trainingLoad.strengthPoints : 0
            return SeasonWorkout(start: r.date.addingTimeInterval(Double(r.startMinute ?? 0) * 60), family: r.family,
                                 provider: String(r.completedActivityId.prefix { $0 != ":" }),
                                 minutes: r.durationMinutes, detailsJSON: r.detailsJSON, segmentsJSON: r.segmentsJSON,
                                 zoneHistogramData: r.zoneHistogramData, hasEnteredTSS: r.hasEnteredTSS,
                                 strengthPoints: strengthPoints > 0 ? strengthPoints : nil)
        }
    }

    /// Every completed workout the athlete rated or annotated, for the feedback
    /// export. Fetches only the columns it reads, never the streams.
    func workoutFeedback() -> [[String: Any]] {
        var descriptor = FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isCompleted },
                                                        sortBy: [SortDescriptor(\.date)])
        descriptor.propertiesToFetch = [\.id, \.date, \.sport, \.durationMinutes, \.tss, \.detailsJSON]
        return ((try? context.fetch(descriptor)) ?? []).compactMap { r in
            let details = r.detailsJSON.jsonObject ?? [:]
            var out: [String: Any] = [:]
            for key in ["feel", "rpe", "notes"] { out[key] = details[key] }
            guard !out.isEmpty else { return nil }
            out["workout_id"] = r.id
            out["date"] = r.date.timeIntervalSince1970
            out["sport"] = r.sport
            out["duration_minutes"] = r.durationMinutes
            let points = r.trainingLoad.strengthPoints
            if points > 0 { out["strength_points"] = points } else { out["tss"] = r.tss }
            return out
        }
    }

    /// Total number of stored completed activities.
    var count: Int {
        (try? context.fetchCount(FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isCompleted }))) ?? 0
    }

    /// Daily load over `[from, to]`, ascending — input for the PMC engine.
    func dailyLoad(from: Date, to: Date) -> [DailyLoad] {
        let strength = performedStrength(from: from, to: to)
        var descriptor = FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isCompleted && $0.date >= from && $0.date <= to },
            sortBy: [SortDescriptor(\.date, order: .forward)]
        )
        descriptor.propertiesToFetch = [\.date, \.tss, \.tssBasis]
        let records = (try? context.fetch(descriptor)) ?? []
        let cal = Calendar.current
        var totals: [Date: TrainingLoad] = [:]
        for r in records {
            totals[cal.startOfDay(for: r.date), default: .init()] +=
                StrengthPoints.load(tss: r.tss ?? 0, entered: r.hasEnteredTSS, strengthSets: strength[r.persistentModelID]?.sets)
        }
        return totals
            .map { DailyLoad(date: $0.key, load: $0.value) }
            .sorted { $0.date < $1.date }
    }

    /// The PMC up to `today` without a forecast, resolved once per store state: every screen
    /// that shows fitness starts from it.
    func fitnessHistory(days: Int, today: Date) -> PMCResult {
        let state = state(on: today)
        if let builtFitness, builtFitness.state == state, builtFitness.days == days { return builtFitness.history }
        let from = Calendar.current.date(byAdding: .day, value: -days, to: today) ?? today
        let history = PMCEngine.compute(dailyLoad: dailyLoad(from: from, to: today), today: today)
        builtFitness = (state, days, history)
        return history
    }
}
