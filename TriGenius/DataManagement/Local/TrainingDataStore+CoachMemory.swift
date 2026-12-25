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
        guard let r = try? context.fetch(FetchDescriptor<ProfileRecord>()).first else {
            return UserProfile()
        }
        var p = UserProfile()
        p.name = r.name
        p.goals = r.goals
        p.motivation = r.motivation
        if let lat = r.latitude, let lon = r.longitude { p.coordinates = (lat, lon) }
        return p
    }

    func coachWeeklyStructure() -> WeeklyStructure {
        guard let r = try? context.fetch(FetchDescriptor<WeeklyStructureRecord>()).first else {
            return WeeklyStructure()
        }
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
        guard let r = try? context.fetch(FetchDescriptor<PreferencesRecord>()).first else {
            return AthletePreferences()
        }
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
        return rows.map { FeedbackEntry(date: $0.date, category: $0.category, feedback: $0.feedback) }
    }

    // MARK: Writes (one section each, mirroring CoachMemory's mutators)

    func saveCoachProfile(_ p: UserProfile) {
        let r = (try? context.fetch(FetchDescriptor<ProfileRecord>()).first) ?? {
            let new = ProfileRecord(); context.insert(new); return new
        }()
        Self.apply(p, to: r)
        try? context.save(); markChanged(thresholdInputs: false)
    }

    func saveCoachWeeklyStructure(_ w: WeeklyStructure) {
        let r = (try? context.fetch(FetchDescriptor<WeeklyStructureRecord>()).first) ?? {
            let new = WeeklyStructureRecord(); context.insert(new); return new
        }()
        Self.apply(w, to: r)
        try? context.save(); markChanged(thresholdInputs: false)
    }

    func saveCoachPreferences(_ p: AthletePreferences) {
        let r = (try? context.fetch(FetchDescriptor<PreferencesRecord>()).first) ?? {
            let new = PreferencesRecord(); context.insert(new); return new
        }()
        Self.apply(p, to: r)
        try? context.save(); markChanged(thresholdInputs: false)
    }

    func saveCoachSportProgress(_ p: SportProgress, for sport: String) {
        let key = sport.lowercased()
        let r = (try? context.fetch(FetchDescriptor<SportProgressRecord>(
            predicate: #Predicate { $0.sport == key })).first) ?? {
            let new = SportProgressRecord(sport: key); context.insert(new); return new
        }()
        Self.apply(p, to: r)
        try? context.save(); markChanged(thresholdInputs: false)
    }

    /// Append one feedback entry and trim to the newest `cap` rows.
    func appendCoachFeedback(_ e: FeedbackEntry, cap: Int) {
        context.insert(FeedbackRecord(date: e.date, category: e.category, feedback: e.feedback))
        let rows = (try? context.fetch(FetchDescriptor<FeedbackRecord>(
            sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        if rows.count > cap { for r in rows[cap...] { context.delete(r) } }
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
            context.insert(FeedbackRecord(date: e.date, category: e.category, feedback: e.feedback))
        }
        try? context.save(); markChanged(thresholdInputs: false)
    }

    // MARK: Struct ↔ record mapping

    private static func apply(_ p: UserProfile, to r: ProfileRecord) {
        r.name = p.name
        r.goals = p.goals
        r.motivation = p.motivation
        r.latitude = p.coordinates?.lat
        r.longitude = p.coordinates?.lon
    }

    private static func apply(_ w: WeeklyStructure, to r: WeeklyStructureRecord) {
        r.maxHours = w.maxHours
        r.preferredRestDay = w.preferredRestDay
        r.longRunDay = w.longRunDay
        r.longRideDay = w.longRideDay
        r.sportRatio = stringKeyed(w.sportRatio)
        r.sportFloors = stringKeyed(w.sportFloors)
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

    private static func apply(_ p: SportProgress, to r: SportProgressRecord) {
        r.currentLevel = p.currentLevel
        r.abilities = p.abilities
        r.limitations = p.limitations
        r.injuriesAffecting = p.injuriesAffecting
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
