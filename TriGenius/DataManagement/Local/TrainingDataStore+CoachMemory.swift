import Foundation
import SwiftData

// MARK: - Coach-memory store API
//
// The athlete's prompt context, stored as the rows in `CoachMemoryModels.swift` so
// it rides the same CloudKit sync.
// `CoachMemory` is the façade that maps these rows to the value structs the app
// consumes; `deleteAllData()` leaves them intact. The struct↔record field mapping
// lives in the `apply`/`make` helpers, shared by the per-section savers and the
// full-restore `replaceCoachMemory`.
extension TrainingDataStore {

    // MARK: Reads

    /// The athlete profile. Defaults when no row exists.
    func coachProfile() -> UserProfile {
        (try? context.fetch(FetchDescriptor<ProfileRecord>()).first).map(Self.make) ?? UserProfile()
    }

    private static func make(from r: ProfileRecord) -> UserProfile {
        var p = UserProfile()
        p.name = r.name
        p.goals = r.goals
        p.motivation = r.motivation
        return p
    }

    func coachWeeklyStructure() -> WeeklyStructure {
        (try? context.fetch(FetchDescriptor<WeeklyStructureRecord>()).first).map(Self.make) ?? WeeklyStructure()
    }

    private static func make(from r: WeeklyStructureRecord) -> WeeklyStructure {
        var w = WeeklyStructure()
        w.maxHours = r.maxHours
        w.preferredRestDay = r.preferredRestDay
        w.longRunDay = r.longRunDay
        w.longRideDay = r.longRideDay
        w.sportRatio = Self.familyMap(r.sportRatio)
        w.sportFloors = Self.familyMap(r.sportFloors)
        w.sports = Set(r.sports.compactMap(SportFamily.init(rawValue:)))
        return w
    }

    func coachPreferences() -> AthletePreferences {
        (try? context.fetch(FetchDescriptor<PreferencesRecord>()).first).map(Self.make) ?? AthletePreferences()
    }

    private static func make(from r: PreferencesRecord) -> AthletePreferences {
        var p = AthletePreferences()
        p.trainingPreferences = r.trainingPreferences
        // Pre-fold structured fields surface as plain entries; the next save
        // clears them on the row so a removed entry can't resurrect.
        p.trainingPreferences.append(contentsOf: AthletePreferences.foldLegacyFields(
            morningWorkouts: r.morningWorkouts, indoorTrainerAvailable: r.indoorTrainerAvailable,
            noSwimDays: r.noSwimDays, noBikeDays: r.noBikeDays, noRunDays: r.noRunDays))
        return p
    }

    func coachSportProgress() -> SportProgressMap {
        let rows = (try? context.fetch(FetchDescriptor<SportProgressRecord>())) ?? []
        var map = SportProgressMap()
        for r in rows { map.setProgress(Self.make(from: r), for: r.sport) }
        return map
    }

    func coachFeedback() -> [FeedbackEntry] {
        let rows = (try? context.fetch(FetchDescriptor<FeedbackRecord>(
            sortBy: [SortDescriptor(\.date, order: .forward)]))) ?? []
        return rows.map { FeedbackEntry(id: $0.id, date: $0.date, category: $0.category, feedback: $0.feedback) }
    }

    // MARK: Writes (one section each, mirroring CoachMemory's mutators)

    func saveCoachProfile(_ p: UserProfile) {
        edit(FetchDescriptor<ProfileRecord>(), new: ProfileRecord.init) { r, _ in Self.apply(p, to: r) }
    }

    func saveCoachWeeklyStructure(_ w: WeeklyStructure) {
        keepFinishedWeeks()
        let stored = coachWeeklyStructure()
        edit(FetchDescriptor<WeeklyStructureRecord>(), new: WeeklyStructureRecord.init) { r, isNew in
            Self.apply(w, to: r, over: isNew ? nil : stored)
        }
    }

    /// `structure` has given strength its first share. The season plan's own numbers (fitness
    /// goals, starting fitness, average load, ramp limit, pinned weeks) grow by what strength adds, so
    /// endurance keeps the load it had; a pinned race week only by its training, because the
    /// race is endurance. All in one save.
    func saveStrengthInPlan(_ structure: WeeklyStructure) {
        keepFinishedWeeks()
        let stored = coachWeeklyStructure()
        let share = structure.strengthShare ?? 0, scale = StrengthInPlan.scale(share: share)
        let events = atpEvents()
        let races = ATPEngine.raceWeeks(shells: seasonLayout(), events: events, thresholds: latestSnapshot(),
                                        bikeSpeed: bikeRaceSpeed(for: events.flatMap(\.legs)))
        let context = ModelContext(container)
        context.author = Self.author
        let row = (try? context.fetch(FetchDescriptor<WeeklyStructureRecord>()).first) ?? {
            let row = WeeklyStructureRecord()
            context.insert(row)
            return row
        }()
        Self.apply(structure, to: row, over: stored)
        for config in (try? context.fetch(FetchDescriptor<ATPConfig>())) ?? [] {
            config.weeklyAverageTSS = scale(config.weeklyAverageTSS)
            config.startingCTL = config.startingCTL.map(scale)
            config.maxRampRate = StrengthInPlan.rampLimit(config.maxRampRate, share: share)
        }
        for event in (try? context.fetch(FetchDescriptor<ATPEvent>())) ?? [] { event.targetCTL = event.targetCTL.map(scale) }
        for week in (try? context.fetch(FetchDescriptor<ATPWeekOverride>())) ?? [] {
            let race = min(week.pinnedTSS, races[TrainingVolume.weekStart(of: week.weekStart)]?.tss ?? 0)
            week.pinnedTSS = (race + scale(week.pinnedTSS - race)).rounded()
        }
        // The plan's curve reads them in the new unit; the goals they had stay.
        for week in (try? context.fetch(FetchDescriptor<FinishedWeekRecord>())) ?? [] {
            guard let load = week.plannedLoad else { continue }
            let race = min(load, races[TrainingVolume.weekStart(of: week.weekStart)]?.tss ?? 0)
            week.plannedLoad = (race + scale(load - race)).rounded()
        }
        try? context.save(); markChanged(thresholdInputs: false)
    }

    func saveCoachPreferences(_ p: AthletePreferences) {
        edit(FetchDescriptor<PreferencesRecord>(), new: PreferencesRecord.init) { r, _ in Self.apply(p, to: r) }
    }

    func saveCoachSportProgress(_ p: SportProgress, for sport: String) {
        let key = sport.lowercased()
        let stored = coachSportProgress().progress(for: key)
        edit(FetchDescriptor<SportProgressRecord>(predicate: #Predicate { $0.sport == key }),
             new: { SportProgressRecord(sport: key) }) { r, isNew in
            Self.apply(p, to: r, over: isNew ? nil : stored)
        }
    }

    /// Change a section's row, or a new one, in a context of its own.
    ///
    /// Never in the main context: SwiftData re-encodes every dictionary and `Codable` array
    /// that was *read* from a row it saves, in arbitrary key order, so an untouched list of
    /// injuries would be exported as changed and overwrite another device's.
    private func edit<R: PersistentModel>(_ row: FetchDescriptor<R>, new: () -> R, _ change: (R, _ isNew: Bool) -> Void) {
        let context = ModelContext(container)
        context.author = Self.author
        if let r = try? context.fetch(row).first {
            change(r, false)
        } else {
            let r = new()
            context.insert(r)
            change(r, true)
        }
        try? context.save(); markChanged(thresholdInputs: false)
    }

    /// Append one feedback entry and trim to the newest `cap` rows.
    func appendCoachFeedback(_ e: FeedbackEntry, cap: Int) {
        context.insert(FeedbackRecord(id: e.id, date: e.date, category: e.category, feedback: e.feedback))
        let rows = (try? context.fetch(FetchDescriptor<FeedbackRecord>(
            sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        if rows.count > cap { for r in rows[cap...] { context.delete(r) } }
        try? context.save(); markChanged(thresholdInputs: false)
    }

    /// Change one feedback entry, or delete it with nil. One that another device deleted in
    /// the meantime comes back as changed.
    func replaceCoachFeedback(id: String, with e: FeedbackEntry?) {
        let row = try? context.fetch(FetchDescriptor<FeedbackRecord>(predicate: #Predicate { $0.id == id })).first
        switch (row, e) {
        case (let row?, let e?): row.category = e.category; row.feedback = e.feedback
        case (let row?, nil): context.delete(row)
        case (nil, let e?): context.insert(FeedbackRecord(id: id, date: e.date, category: e.category, feedback: e.feedback))
        case (nil, nil): return
        }
        try? context.save(); markChanged(thresholdInputs: false)
    }

    /// Full restore from an imported coach_memory.json — wipe every coach-memory
    /// row, then write the supplied state. Matches `importJSON`'s replace-not-merge
    /// semantics. Leaves the time-series / ATP rows untouched.
    func replaceCoachMemory(profile: UserProfile,
                            weeklyStructure: WeeklyStructure, preferences: AthletePreferences,
                            sportProgress: SportProgressMap, feedback: [FeedbackEntry]) {
        try? context.delete(model: ProfileRecord.self)
        try? context.delete(model: WeeklyStructureRecord.self)
        try? context.delete(model: PreferencesRecord.self)
        try? context.delete(model: SportProgressRecord.self)
        try? context.delete(model: FeedbackRecord.self)

        let pr = ProfileRecord(); Self.apply(profile, to: pr)
        context.insert(pr)
        let wr = WeeklyStructureRecord(); Self.apply(weeklyStructure, to: wr); context.insert(wr)
        let prefR = PreferencesRecord(); Self.apply(preferences, to: prefR); context.insert(prefR)
        for sport in sportProgress.toDict().keys {
            let sr = SportProgressRecord(sport: sport.lowercased())
            Self.apply(sportProgress.progress(for: sport), to: sr)
            context.insert(sr)
        }
        for e in feedback {
            context.insert(FeedbackRecord(id: e.id, date: e.date, category: e.category, feedback: e.feedback))
        }
        try? context.save(); markChanged(thresholdInputs: false)
    }

    // MARK: Two rows for one section
    //
    // A device that writes a section before its first import creates a second row.

    /// Fold duplicate section rows into one each. Doesn't save.
    func mergeCoachMemoryRows() {
        merge(ProfileRecord.self, make: Self.make, apply: { Self.apply($0, to: $1) })
        merge(WeeklyStructureRecord.self, make: Self.make, apply: { Self.apply($0, to: $1) }) { kept, other in
            // The sports question is answered on its own, so the answer says nothing about
            // which row holds the athlete's settings; it joins them as if given there.
            var merged = kept.filling(from: other)
            if kept.sports.isEmpty {
                merged.chooseSports(other.sports)
                if let share = other.strengthShare, share > 0, !kept.countsStrength { merged.includeStrength(share: share) }
            }
            return merged
        }
        merge(PreferencesRecord.self, make: Self.make, apply: { Self.apply($0, to: $1) })
        merge(SportProgressRecord.self, by: \.sport, make: Self.make, apply: { Self.apply($0, to: $1) })
    }

    /// Per `key` the row with the most filled in stays, and takes what it leaves empty from
    /// the others. The ranking reads content alone, so every device keeps the same row
    /// whatever order it holds them in.
    private func merge<R: PersistentModel, S: CoachMemorySection>(
        _ type: R.Type, by key: (R) -> String = { _ in "" },
        make: (R) -> S, apply: (S, R) -> Void,
        combine: ((S, S) -> S)? = nil
    ) {
        for rows in Dictionary(grouping: (try? context.fetch(FetchDescriptor<R>())) ?? [], by: key).values where rows.count > 1 {
            let ranked = rows
                .map { row in
                    let section = make(row), filled = section.filled
                    return (row: row, section: section, count: filled.keys.count { $0 != "sports" },
                            text: String(compactJSON: filled))
                }
                .sorted { ($0.count, $0.text) > ($1.count, $1.text) }
            apply(ranked.dropFirst().reduce(ranked[0].section) {
                combine?($0, $1.section) ?? $0.filling(from: $1.section)
            }, ranked[0].row)
            for loser in ranked.dropFirst() { context.delete(loser.row) }
        }
    }

    // MARK: Struct ↔ record mapping

    private static func apply(_ p: UserProfile, to r: ProfileRecord) {
        r.name = p.name
        r.goals = p.goals
        r.motivation = p.motivation
    }

    /// `stored` is what the row holds already: an equal dictionary or `Codable` array is left
    /// alone (see `edit`). nil writes everything.
    private static func apply(_ w: WeeklyStructure, to r: WeeklyStructureRecord, over stored: WeeklyStructure? = nil) {
        r.maxHours = w.maxHours
        r.preferredRestDay = w.preferredRestDay
        r.longRunDay = w.longRunDay
        r.longRideDay = w.longRideDay
        if stored?.sportRatio != w.sportRatio { r.sportRatio = stringKeyed(w.sportRatio) }
        if stored?.sportFloors != w.sportFloors { r.sportFloors = stringKeyed(w.sportFloors) }
        r.sports = w.sportKeys
    }

    private static func apply(_ p: AthletePreferences, to r: PreferencesRecord) {
        r.trainingPreferences = p.trainingPreferences
        // Clear the pre-fold structured fields the read path folded in — leaving
        // them set would re-append the folded entries after a removal.
        r.noSwimDays = []; r.noBikeDays = []; r.noRunDays = []
        r.morningWorkouts = nil
        r.indoorTrainerAvailable = nil
    }

    private static func apply(_ p: SportProgress, to r: SportProgressRecord, over stored: SportProgress? = nil) {
        r.currentLevel = p.currentLevel
        r.abilities = p.abilities
        if stored?.limitations != p.limitations { r.limitations = p.limitations }
        if stored?.injuriesAffecting != p.injuriesAffecting { r.injuriesAffecting = p.injuriesAffecting }
        r.currentFocus = p.currentFocus
        r.maxContinuous = p.maxContinuous
        r.equipment = p.equipment
        r.notes = p.notes
        r.trainingPlace = p.trainingPlace
        r.excludedAreas = p.excludedAreas
    }

    private static func make(from r: SportProgressRecord) -> SportProgress {
        var p = SportProgress()
        p.currentLevel = r.currentLevel
        p.abilities = r.abilities
        p.limitations = r.limitations
        p.injuriesAffecting = r.injuriesAffecting
        p.currentFocus = r.currentFocus
        p.maxContinuous = r.maxContinuous
        p.equipment = r.equipment
        p.notes = r.notes
        p.trainingPlace = r.trainingPlace
        p.excludedAreas = r.excludedAreas
        return p
    }

    private static func familyMap(_ d: [String: Double]) -> [SportFamily: Double] {
        var out: [SportFamily: Double] = [:]
        for (k, v) in d { if let fam = SportFamily(rawValue: k.lowercased()) { out[fam] = v } }
        return out
    }
    private static func stringKeyed(_ m: [SportFamily: Double]) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: m.map { ($0.key.rawValue, $0.value) })
    }
}
