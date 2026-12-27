import Foundation
import Combine

// MARK: - Coach Memory
//
// The athlete profile, preferences, weekly structure, sport progress and feedback
// the coach reasons over. Backed by SwiftData rows (`CoachMemoryModels.swift`) so it
// rides the one CloudKit sync; this class is the `@MainActor` façade that assembles
// those rows into the value structs the app consumes and writes mutations back.
// Snake_case keys (`init(from:)` / `toDict()`) so the coach_memory.json import/export
// round-trips.

/// Errors surfaced by `CoachMemory.importJSON`.
enum MemoryImportError: LocalizedError {
    case invalidFormat
    var errorDescription: String? {
        switch self {
        case .invalidFormat: return "This file isn't a valid coach_memory.json."
        }
    }
}

@MainActor
final class CoachMemory: ObservableObject {

    // MARK: - Stored data

    @Published private(set) var userProfile: UserProfile
    @Published private(set) var weeklyStructure: WeeklyStructure
    @Published private(set) var preferences: AthletePreferences
    @Published private(set) var sportProgress: SportProgressMap
    @Published private(set) var feedbackHistory: [FeedbackEntry]

    private let store: TrainingDataStore
    private var importObserver: AnyCancellable?

    // MARK: - Init

    /// Assembled from the SwiftData coach-memory rows. The rows are authoritative: another
    /// device's changes land there while this app runs, so every mutator below edits the
    /// stored section, never the published copy, and an import refreshes the copies.
    init(store: TrainingDataStore = .shared) {
        self.store = store
        userProfile = store.coachProfile()
        weeklyStructure = store.coachWeeklyStructure()
        preferences = store.coachPreferences()
        sportProgress = store.coachSportProgress()
        feedbackHistory = store.coachFeedback()
        importObserver = NotificationCenter.default.publisher(for: .trainingDataDidImport, object: store)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
    }

    private func reload() {
        userProfile = store.coachProfile()
        weeklyStructure = store.coachWeeklyStructure()
        preferences = store.coachPreferences()
        sportProgress = store.coachSportProgress()
        feedbackHistory = store.coachFeedback()
    }

    // MARK: - Persistence

    /// Write the whole in-memory state back to the store as a full replace — used by
    /// `importJSON`'s restore. The per-section mutators below persist incrementally.
    private func persistAll() {
        store.replaceCoachMemory(
            profile: userProfile,
            weeklyStructure: weeklyStructure, preferences: preferences,
            sportProgress: sportProgress, feedback: feedbackHistory)
    }

    /// Erase all coach memory to a fresh state — part of the in-app "Delete all my
    /// data". Clears the in-memory copy and the backing rows (which propagates to
    /// the CloudKit mirror).
    func reset() {
        userProfile = UserProfile()
        weeklyStructure = WeeklyStructure()
        preferences = AthletePreferences()
        sportProgress = SportProgressMap()
        feedbackHistory = []
        persistAll()
    }

    /// Replace the entire in-memory state from a `coach_memory.json` payload — the
    /// same shape `save()` writes and the debug view shows — and persist it.
    /// Sections missing from the file reset to their defaults: this is a full
    /// restore, not a merge. Performance scalars (FTP, CSS, …) carried by an
    /// exported/legacy profile stay on the in-memory `userProfile` so the caller
    /// can seed them into the metric time series (`UserProfile.toDict()` no longer
    /// persists them — see its comment).
    func importJSON(_ data: Data) throws {
        let object = try JSONSerialization.jsonObject(with: data)
        guard let raw = object as? [String: Any] else { throw MemoryImportError.invalidFormat }

        userProfile = (raw["user_profile"] as? [String: Any]).map { UserProfile(from: $0) } ?? UserProfile()
        weeklyStructure = (raw["weekly_structure"] as? [String: Any]).map { WeeklyStructure(from: $0) } ?? WeeklyStructure()
        preferences = (raw["preferences"] as? [String: Any]).map { AthletePreferences(from: $0) } ?? AthletePreferences()
        sportProgress = (raw["sport_progress"] as? [String: Any]).map { SportProgressMap(from: $0) } ?? SportProgressMap()
        feedbackHistory = (raw["feedback_history"] as? [[String: Any]] ?? []).compactMap(FeedbackEntry.init(from:))
        persistAll()
    }

    // MARK: - Debug helpers

    /// Path of the SwiftData store now backing coach memory (debug display).
    var storageFilePath: String { store.storeFilePath }

    /// The current in-memory state serialized as pretty-printed JSON.
    /// Falls back to the on-disk file if serialization fails.
    var prettyPrintedJSON: String {
        let dict: [String: Any] = [
            "user_profile": userProfile.toDict(),
            "weekly_structure": weeklyStructure.toDict(),
            "preferences": preferences.toDict(),
            "sport_progress": sportProgress.toDict(),
            "feedback_history": feedbackHistory.map { $0.toDict() }
        ]
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    // MARK: - Mutation helpers

    func updateProfile(_ update: (inout UserProfile) -> Void) {
        var profile = store.coachProfile()
        update(&profile)
        userProfile = profile
        store.saveCoachProfile(profile)
    }

    func updateWeeklyStructure(_ update: (inout WeeklyStructure) -> Void) {
        var structure = store.coachWeeklyStructure()
        update(&structure)
        weeklyStructure = structure
        store.saveCoachWeeklyStructure(structure)
    }

    /// Replace the athlete's sports. Strength chosen before there is a season plan gets its
    /// share at once; an existing plan's goals grow only when the athlete says so
    /// (`includeStrength`).
    func chooseSports(_ chosen: Set<SportFamily>) {
        let isNew = !weeklyStructure.trains(.strength) && store.atpParams() == nil
        updateWeeklyStructure {
            $0.chooseSports(chosen)
            if isNew, $0.offersStrength { $0.includeStrength(share: WeeklyStructure.startStrengthShare) }
        }
    }

    /// Count strength in the season plan from now on, its goals raised by `share`.
    func includeStrength(share: Double) {
        var structure = store.coachWeeklyStructure()
        // A share that came from another device in the meantime has raised the goals already.
        if structure.offersStrength {
            structure.includeStrength(share: share)
            store.saveStrengthInPlan(structure)
        }
        weeklyStructure = structure
    }

    func updatePreferences(_ update: (inout AthletePreferences) -> Void) {
        var stored = store.coachPreferences()
        update(&stored)
        preferences = stored
        store.saveCoachPreferences(stored)
    }

    func updateSportProgress(sport: String, _ update: (inout SportProgress) -> Void) {
        var sports = store.coachSportProgress()
        var sp = sports.progress(for: sport)
        update(&sp)
        sports.setProgress(sp, for: sport)
        sportProgress = sports
        store.saveCoachSportProgress(sp, for: sport)
    }

    func addFeedback(_ text: String, category: String = "general") {
        store.appendCoachFeedback(FeedbackEntry(date: Date(), category: category, feedback: text), cap: 50)
        feedbackHistory = store.coachFeedback()
    }

    /// Change one feedback note, or delete it with nil.
    func updateFeedback(id: String, to entry: FeedbackEntry?) {
        store.replaceCoachFeedback(id: id, with: entry)
        feedbackHistory = store.coachFeedback()
    }

    /// Every hard limit, sport by sport: limitations, then injuries.
    var hardLimits: [HardLimit] {
        SportFamily.selectable.flatMap { sport in
            let progress = sportProgress.progress(for: sport.coachName)
            return progress.limitations.map { HardLimit(sport: sport, entry: .limitation($0)) }
                + progress.injuriesAffecting.map { HardLimit(sport: sport, entry: .injury($0)) }
        }
    }

    /// Add (`old` nil), change or delete (`new` nil) one hard limit.
    func replaceLimit(_ old: HardLimit?, with new: HardLimit?) {
        for sport in SportFamily.selectable where sport == old?.sport || sport == new?.sport {
            let old = old.flatMap { $0.sport == sport ? $0.entry : nil }
            let new = new.flatMap { $0.sport == sport ? $0.entry : nil }
            updateSportProgress(sport: sport.coachName) {
                $0.limitations.replaceEntry(old?.limitation, with: new?.limitation)
                $0.injuriesAffecting.replaceEntry(old?.injury, with: new?.injury)
            }
        }
    }

    // MARK: - Context summary for LLM

    /// Performance metrics (FTP, CSS, …) are auto-synced from the data source and
    /// are deliberately NOT requested here — the coach neither asks for nor edits
    /// them. Only profile facts the athlete must supply are listed.
    func missingInfo(performance: PerformanceSnapshot) -> [String] {
        missingProfile + (performance.maxHR == nil ? ["maximum heart rate"] : [])
    }

    private var missingProfile: [String] {
        var items: [String] = []
        if userProfile.name == nil { items.append("athlete name") }
        if userProfile.goals.isEmpty { items.append("training goals (e.g. triathlon, marathon)") }
        if weeklyStructure.maxHours == nil { items.append("maximum training hours per week") }
        return items
    }

    /// The question every athlete is asked once. Apart from `missingInfo`: for an athlete
    /// whose profile is otherwise complete it doesn't reopen the onboarding.
    var needsSports: Bool { weeklyStructure.sports.isEmpty }

    /// Feedback older than this leaves the prompt (the rows stay in the DB) —
    /// the MEMORY prompt section tells the coach to promote anything durable to
    /// the profile before it ages out.
    static let feedbackWindowWeeks = 8

    /// The feedback the prompt carries, oldest first.
    var recentFeedback: [FeedbackEntry] {
        let cutoff = Calendar.current.date(byAdding: .weekOfYear, value: -Self.feedbackWindowWeeks, to: Date()) ?? Date()
        return feedbackHistory.filter { $0.date >= cutoff }.suffix(10)
    }

    /// `history` is the full performance-metric time series
    /// (`TrainingDataStore.performanceHistory()`): the latest values plus the
    /// as-of-3-months-ago snapshot behind each marker's "was" annotation.
    func contextSummary(history: PerformanceHistory) -> String {
        let now = history.snapshot(asOf: .distantFuture)
        let prev = history.snapshot(
            asOf: Calendar.current.date(byAdding: .month, value: -3, to: Date()) ?? Date()
        )
        var parts = ["=== ATHLETE ==="]

        parts.append("[xxxx] tags on entries below are internal removal ids for the update tools — never show or mention them to the athlete.")

        let missing = missingInfo(performance: now)
        if !missing.isEmpty {
            parts.append("\n⚠️ MISSING INFORMATION (please ask the athlete):")
            missing.forEach { parts.append("  - \($0)") }
            if needsSports { parts.append("  - which sports they train: swimming, cycling, running, strength") }
        }

        parts.append(contentsOf: athleteLines)

        // Physiological markers, each annotated with its 3-months-ago value when
        // it changed. Garmin running power is deliberately not rendered (its watt
        // scale isn't comparable to cycling and invites bad comparisons).
        var markers: [String] = []
        // `note` is appended *after* the comparison: an "estimated" annotation on the
        // current value must not make an unchanged marker read as a change.
        func marker(_ label: String, _ cur: String?, _ was: String?, _ note: String = "") {
            guard let cur else { return }
            markers.append(was != nil && was != cur
                           ? "\(label) \(cur)\(note) (was \(was!))" : "\(label) \(cur)\(note)")
        }
        func basis(_ key: String, _ isEstimated: Bool) -> String {
            guard isEstimated, let note = PerformanceMetric.metric(for: key)?.estimateNote else { return "" }
            return " (\(note.prefix(1).lowercased())\(note.dropFirst().trimmingCharacters(in: ["."])))"
        }
        marker("FTP", now.cyclingFTP.map { "\($0) W" }, prev.cyclingFTP.map { "\($0) W" },
               basis("cycling_ftp", now.cyclingFTPIsEstimated))
        marker("CP", now.criticalPower.map { "\(Int($0.rounded())) W" },
               prev.criticalPower.map { "\(Int($0.rounded())) W" },
               now.criticalPowerRange.map { " (estimated, 80 % range \(Int($0.lowerBound.rounded()))–\(Int($0.upperBound.rounded())) W)" } ?? "")
        marker("W′", now.wPrimeKJ.map { String(format: "%.1f kJ", $0) },
               prev.wPrimeKJ.map { String(format: "%.1f kJ", $0) },
               now.wPrimeRange.map { String(format: " (estimated, 80 %% range %.1f–%.1f kJ)", $0.lowerBound, $0.upperBound) } ?? "")
        marker("max HR", now.maxHR.map { "\($0) bpm" }, prev.maxHR.map { "\($0) bpm" })
        marker("LTHR", now.lactateThrHR.map { "\($0) bpm" }, prev.lactateThrHR.map { "\($0) bpm" },
               basis("lactate_threshold_hr", now.lactateThrHRIsEstimated))
        marker("LT pace", now.lactateThrPaceFormatted.map { "\($0)/km" }, prev.lactateThrPaceFormatted.map { "\($0)/km" },
               basis("lactate_threshold_speed", now.lactateThrPaceIsEstimated))
        marker("CSS", now.cssPaceFormatted.map { "\($0)/100m" }, prev.cssPaceFormatted.map { "\($0)/100m" })
        marker("VO2max run", now.vo2maxRunning.map { String(format: "%.0f", $0) }, prev.vo2maxRunning.map { String(format: "%.0f", $0) },
               basis("vo2max_running", now.vo2maxRunningIsEstimated))
        marker("VO2max bike", now.vo2maxCycling.map { String(format: "%.0f", $0) }, prev.vo2maxCycling.map { String(format: "%.0f", $0) },
               basis("vo2max_cycling", now.vo2maxCyclingIsEstimated))
        if !markers.isEmpty {
            parts.append("Markers (current; \"was\" = 3 months ago): " + markers.joined(separator: " · "))
        }

        // The bounds `hr_zones_seconds` is counted on; the coach must not assume its own.
        let hrZones = [("run", SportFamily.run), ("bike", .bike)].compactMap { label, family in
            ZoneMetric.heartRate.upperBounds(snapshot: now, family: family).map { bounds in
                (label, (0..<5).compactMap { zone in
                    ZoneMetric.heartRate.rangeText(zone: zone, bounds: bounds).map { "Z\(zone + 1) \($0)" }
                }.joined(separator: ", "))
            }
        }
        if !hrZones.isEmpty {
            parts.append("Heart rate zones (\(now.hrZones.model.title)): " + (Set(hrZones.map(\.1)).count == 1
                ? hrZones[0].1 : hrZones.map { "\($0): \($1)" }.joined(separator: " · ")))
        }

        for section in noteSections(feedback: recentFeedback) where !section.lines.isEmpty {
            parts.append("\n\(section.title) (\(section.note)):")
            parts.append(contentsOf: section.lines.map { "- \($0)" })
        }

        return parts.joined(separator: "\n")
    }

    /// Who the athlete is, how their week looks and what they train for.
    private var athleteLines: [String] {
        var identity: [String] = []
        if let name = userProfile.name { identity.append(name) }
        if let maxH = weeklyStructure.maxHours { identity.append("max \(maxH) h/wk") }
        if let day = weeklyStructure.preferredRestDay { identity.append("rest day \(day)") }
        if let day = weeklyStructure.longRunDay { identity.append("long run \(day)") }
        if let day = weeklyStructure.longRideDay { identity.append("long ride \(day)") }
        var lines = identity.isEmpty ? [] : [identity.joined(separator: " · ")]
        lines.append(sportsLine)
        let motivation = userProfile.motivation.map { "motivation: \($0)" }
        if !userProfile.goals.isEmpty {
            let goals = userProfile.goals.map { "[\(MemoryRef.id($0))] \($0)" }.joined(separator: ", ")
            lines.append("Goals: " + [goals, motivation].compactMap { $0 }.joined(separator: " — "))
        } else if let motivation {
            lines.append("No goal yet — " + motivation)
        }
        return lines
    }

    /// Everything that binds the coach, one line each. `tagged` puts the handle the coach's
    /// `remove_*` fields take in front.
    func hardLimitLines(tagged: Bool) -> [String] {
        var lines = hardLimits.map { limit in
            let sport = limit.sport.coachName
            let (id, text) = switch limit.entry {
            case .limitation(let l): (l.refId, "\(sport): \(l.item)" + (l.reason.map { " (\($0))" } ?? ""))
            case .injury(let i): (i.refId, "\(sport) injury: \(i.injury) — \(i.impact)")
            }
            return tagged ? "[\(id)] \(text)" : text
        }
        let strength = sportProgress.progress(for: "strength").strengthProfile
        for area in StrengthProfile.Area.allCases where strength.excludedAreas.contains(area) {
            lines.append("strength: works around the \(area.label.lowercased()) — no exercise loading the \(area.group.label.lowercased())" + (tagged ? " (get_exercises already leaves them out)" : ""))
        }
        return lines
    }

    /// The athlete's notes by how much they bind the coach.
    private func noteSections(feedback: [FeedbackEntry]) -> [(title: String, note: String, lines: [String])] {
        let sportLines = SportFamily.selectable.compactMap { family -> String? in
            let sp = sportProgress.progress(for: family.coachName)
            var bits: [String] = []
            if let lvl = sp.currentLevel { bits.append("level \(lvl)") }
            if !sp.abilities.isEmpty { bits.append("can do: \(sp.abilities.joined(separator: ", "))") }
            if let focus = sp.currentFocus { bits.append("focus: \(focus)") }
            if let longest = sp.maxContinuous { bits.append("longest continuous: \(longest)") }
            if !sp.equipment.isEmpty { bits.append("equipment: \(sp.equipment.joined(separator: ", "))") }
            if let place = sp.strengthProfile.place { bits.append("trains at: \(place.label.lowercased())") }
            if let notes = sp.notes { bits.append("notes: \(notes)") }
            return bits.isEmpty ? nil : "\(family.coachName): \(bits.joined(separator: "; "))"
        }

        return [
            ("HARD LIMITS", "binding — never prescribe against these", hardLimitLines(tagged: true)),
            ("PREFERENCES", "honor by default; the athlete may override",
             preferences.trainingPreferences.map { "[\(MemoryRef.id($0))] \($0)" }),
            ("SPORT NOTES", "facts about the athlete", sportLines),
            ("RECENT FEEDBACK", "last \(Self.feedbackWindowWeeks) weeks, newest first",
             feedback.reversed().map { "\(DateFormatter.ymd.string(from: $0.date)) [\($0.category)] \($0.feedback)" }),
        ]
    }

    /// Everything the athlete context says out of this memory or asks for, one fact a line.
    /// All feedback is in it, so a note that only ages out of the prompt is no change.
    var facts: [String] {
        missingProfile.map { "MISSING INFORMATION: \($0)" } + athleteLines + noteSections(feedback: feedbackHistory).flatMap { section in section.lines.map { "\(section.title): \($0)" } }
    }

    /// What tells a running conversation that the facts its frozen prompt holds have
    /// changed; nil when they haven't.
    static func changeNote(from told: [String], to now: [String]) -> String? {
        let gone = told.filter { !now.contains($0) }, new = now.filter { !told.contains($0) }
        guard !gone.isEmpty || !new.isEmpty else { return nil }
        return "[Profile changed:\n" + (gone.map { "- no longer true: \($0)" } + new.map { "- true now: \($0)" }).joined(separator: "\n") + "]"
    }

    /// The athlete's sports and the split of the week's load, as the coach reads them.
    var sportsLine: String {
        guard !needsSports else { return "Sports: not chosen yet" }
        let names = SportFamily.selectable.filter(weeklyStructure.sports.contains).map(\.coachName).joined(separator: ", ")
        let ratio = weeklyStructure.effectiveRatio
        let notIncluded = weeklyStructure.offersStrength
            ? "; strength is not in the season plan yet and has no weekly goal — only the athlete can include it, in Settings → Sports & Targets" : ""
        guard !ratio.isEmpty else { return "Sports: \(names) — no weekly load target\(notIncluded)" }
        let split = SportFamily.selectable.compactMap { family in
            ratio[family].map { "\(family.coachName) \(Int(($0 * 100).rounded())) %" }
        }.joined(separator: ", ")
        return "Sports: \(names) — weekly load target split: \(split)\(notIncluded)"
    }
}

// MARK: - Sub-models

/// One section of the coach memory, as the dict its `coach_memory.json` entry is.
protocol CoachMemorySection {
    init()
    init(from d: [String: Any])
    func toDict() -> [String: Any]
}

extension CoachMemorySection {
    /// The entries the athlete has filled in: those that differ from a new section's.
    var filled: [String: Any] {
        let blank = Self().toDict() as NSDictionary
        var filled: [String: Any] = [:]
        for (key, value) in toDict() where !(value as AnyObject).isEqual(blank[key]) { filled[key] = value }
        return filled
    }

    /// This section with what it leaves empty taken from `other`.
    func filling(from other: Self) -> Self {
        Self(from: toDict().merging(other.filled) { _, new in new }.merging(filled) { _, own in own })
    }
}

struct UserProfile: CoachMemorySection {
    var name: String?
    var goals: [String] = []
    /// The "why" behind the goals — changes coaching trade-offs, not just tone.
    var motivation: String?

    // Performance/biometric values. Performance metrics (FTP, CSS, VO2max,
    // lactate-threshold HR, max HR, weight and HR/power zones) live in the SwiftData
    // time series (`PerformanceMetricRecord`); these are parsed from an imported
    // `coach_memory.json` only so the manual import can lift them into the DB, and
    // are no longer written back (see `toDict()`).
    var ftp: Int?
    var cssPace: String?
    var vo2max: Double?
    var lactateThrHR: Int?
    var maxHR: Int?
    var weightKg: Double?
    var zones: [String: Any] = [:]

    init() {}

    init(from d: [String: Any]) {
        name = d["name"] as? String
        ftp = d["ftp"] as? Int
        maxHR = d["max_hr"] as? Int
        cssPace = d["css_pace_per_100m"] as? String
        goals = d["goals"] as? [String] ?? []
        motivation = d["motivation"] as? String
        vo2max = d["vo2max"] as? Double
        weightKg = d["weight_kg"] as? Double
        lactateThrHR = d["lactate_threshold_hr"] as? Int
        zones = d["zones"] as? [String: Any] ?? [:]
    }

    func toDict() -> [String: Any] {
        // Performance/biometric values (ftp, css, vo2max, lactate_threshold_hr,
        // max_hr, weight_kg, zones) intentionally omitted — they now live in the
        // performance-metric time series (`PerformanceMetricRecord`).
        var d: [String: Any] = [
            "goals": goals
        ]
        if let v = name { d["name"] = v }
        if let v = motivation { d["motivation"] = v }
        return d
    }
}

struct WeeklyStructure: CoachMemorySection, Equatable {
    var maxHours: Int?
    var preferredRestDay: String?
    var longRunDay: String?
    var longRideDay: String?
    /// Per-sport weights of the week's points (approach A) — the only sport-aware input to
    /// the otherwise sport-agnostic ATP. Defaults to the classic 20/50/30 swim/bike/run;
    /// keys are `SportFamily` raw values. Strength has a weight only from
    /// `includeStrength` on (see `countsStrength`).
    var sportRatio: [SportFamily: Double] = WeeklyStructure.defaultSportRatio
    /// Optional per-discipline minimum weekly TSS (e.g. a swim floor for a bike-heavy
    /// athlete who'd otherwise neglect it). Empty by default.
    var sportFloors: [SportFamily: Double] = [:]
    /// The athlete's sports, strength included; empty = never asked. Chosen through
    /// `chooseSports`. `sportRatio` keeps the share of a sport that is off.
    var sports: Set<SportFamily> = []

    static let defaultSportRatio: [SportFamily: Double] = [.swim: 0.20, .bike: 0.50, .run: 0.30]

    init() {}

    init(from d: [String: Any]) {
        maxHours = d["max_hours"] as? Int
        preferredRestDay = d["preferred_rest_day"] as? String
        longRunDay = d["long_run_day"] as? String
        longRideDay = d["long_ride_day"] as? String
        if let r = d["sport_ratio"] as? [String: Any] { sportRatio = WeeklyStructure.familyMap(r) }
        if let f = d["sport_floors"] as? [String: Any] { sportFloors = WeeklyStructure.familyMap(f) }
        if let s = d["sports"] as? [String] { sports = Set(s.compactMap(SportFamily.init(rawValue:))) }
    }

    func toDict() -> [String: Any] {
        var d: [String: Any] = [:]
        if let v = maxHours { d["max_hours"] = v }
        if let v = preferredRestDay { d["preferred_rest_day"] = v }
        if let v = longRunDay { d["long_run_day"] = v }
        if let v = longRideDay { d["long_ride_day"] = v }
        if !sportRatio.isEmpty { d["sport_ratio"] = stringKeyed(sportRatio) }
        if !sportFloors.isEmpty { d["sport_floors"] = stringKeyed(sportFloors) }
        if !sports.isEmpty { d["sports"] = sportKeys }
        return d
    }

    // MARK: Sports

    /// `sports` as stored keys, in display order.
    var sportKeys: [String] { SportFamily.selectable.filter(sports.contains).map(\.rawValue) }

    /// Whether the athlete trains `family`. Until they were asked, an endurance sport
    /// with a share of the week counts.
    func trains(_ family: SportFamily) -> Bool {
        sports.isEmpty ? (sportRatio[family] ?? 0) > 0 : sports.contains(family)
    }

    /// The week's split over the athlete's sports, summing to 1 — the one rule behind every
    /// weekly target. Empty for an athlete whose only sport is strength without a share.
    var effectiveRatio: [SportFamily: Double] {
        let shares = sportRatio.filter { SportFamily.selectable.contains($0.key) && $0.value > 0 && trains($0.key) }
        let total = shares.total
        return shares.mapValues { $0 / total }
    }

    /// Whether the season plan and the weekly goals count strength: once it was given a
    /// share. Until then every goal is an endurance one, and none may change without the
    /// athlete's say.
    var countsStrength: Bool { (sportRatio[.strength] ?? 0) > 0 }

    /// The sports the season plan and the weekly goals count.
    var countedSports: [SportFamily] { countsStrength ? SportFamily.selectable : SportFamily.triathlon }

    /// Strength's part of the season plan's load; nil while the plan doesn't count it.
    var strengthShare: Double? { countsStrength ? effectiveRatio[.strength] ?? 0 : nil }

    /// Whether strength is one of the sports and could still join the season plan.
    var offersStrength: Bool { trains(.strength) && !countsStrength }

    /// Strength's share for an athlete who starts out with it.
    nonisolated static let startStrengthShare = 0.2

    /// Give strength `share` of the week, the endurance sports keeping their proportions.
    /// As the only sport it has the whole week; what is stored then is its share for the
    /// day another sport joins.
    mutating func includeStrength(share: Double) {
        let endurance = sportRatio.filter { SportFamily.triathlon.contains($0.key) }
        let trained = endurance.filter { trains($0.key) }.total
        let whole = trained > 0 ? trained : endurance.total > 0 ? endurance.total : 1
        let share = trained > 0 ? share : Self.startStrengthShare
        sportRatio[.strength] = whole * share / (1 - share)
    }

    /// Replace the athlete's sports. An endurance sport without a share starts at its
    /// default one. No-op for an empty set, which would read as "never asked".
    mutating func chooseSports(_ chosen: Set<SportFamily>) {
        let chosen = chosen.intersection(SportFamily.selectable)
        guard !chosen.isEmpty else { return }
        sports = chosen
        let total = sportRatio.values.reduce(0, +)
        for (family, share) in Self.defaultSportRatio where chosen.contains(family) && (sportRatio[family] ?? 0) <= 0 {
            sportRatio[family] = share * (total > 0 ? total : 1)
        }
    }

    /// Set the split over the trained sports; a sport that is off keeps its share of the whole.
    mutating func setEffectiveRatio(_ ratio: [SportFamily: Double]) {
        let total = sportRatio.values.reduce(0, +)
        let trained = sportRatio.filter { ratio[$0.key] != nil }.values.reduce(0, +)
        for (family, share) in ratio { sportRatio[family] = share * trained / total }
        for family in sportRatio.keys where ratio[family] == nil { sportRatio[family]! /= total }
    }

    /// The endurance sports a race includes that the athlete has switched off.
    func switchedOff(in legs: [RaceLeg]) -> [SportFamily] {
        SportFamily.triathlon.filter { family in !trains(family) && legs.contains { $0.sport == family } }
    }

    private static func familyMap(_ d: [String: Any]) -> [SportFamily: Double] {
        var out: [SportFamily: Double] = [:]
        for (k, v) in d {
            guard let fam = SportFamily(rawValue: k.lowercased()), let n = (v as? NSNumber)?.doubleValue else { continue }
            out[fam] = n
        }
        return out
    }
    private func stringKeyed(_ m: [SportFamily: Double]) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: m.map { ($0.key.rawValue, $0.value) })
    }
}

struct AthletePreferences: CoachMemorySection {
    /// Free-text training likes/dislikes ("Run: likes strides"). Honored by
    /// default when building workouts — guidance, not binding limitations. The
    /// one uniform preference list: former structured fields (morning workouts,
    /// indoor trainer, no-X-days) fold into it as plain entries so every
    /// preference is removable the same way.
    var trainingPreferences: [String] = []

    init() {}

    init(from d: [String: Any]) {
        trainingPreferences = d["training_preferences"] as? [String] ?? []
        trainingPreferences.append(contentsOf: Self.foldLegacyFields(
            morningWorkouts: d["morning_workouts"] as? Bool,
            indoorTrainerAvailable: d["indoor_trainer_available"] as? Bool,
            noSwimDays: d["no_swim_days"] as? [String] ?? [],
            noBikeDays: d["no_bike_days"] as? [String] ?? [],
            noRunDays: d["no_run_days"] as? [String] ?? []))
    }

    func toDict() -> [String: Any] {
        ["training_preferences": trainingPreferences]
    }

    /// Render pre-fold structured preference fields (legacy imports and
    /// pre-migration store rows) as the plain-text entries they map to.
    static func foldLegacyFields(morningWorkouts: Bool?, indoorTrainerAvailable: Bool?,
                                 noSwimDays: [String], noBikeDays: [String], noRunDays: [String]) -> [String] {
        var entries: [String] = []
        if let v = morningWorkouts { entries.append(v ? "prefers morning workouts" : "prefers not to train in the morning") }
        if let v = indoorTrainerAvailable { entries.append(v ? "indoor trainer available" : "no indoor trainer") }
        if !noSwimDays.isEmpty { entries.append("no swim on: \(noSwimDays.joined(separator: ", "))") }
        if !noBikeDays.isEmpty { entries.append("no bike on: \(noBikeDays.joined(separator: ", "))") }
        if !noRunDays.isEmpty { entries.append("no run on: \(noRunDays.joined(separator: ", "))") }
        return entries
    }
}

struct SportProgressMap {
    private var map: [String: SportProgress] = [:]

    init() {}

    init(from d: [String: Any]) {
        for (key, val) in d {
            if let sp = val as? [String: Any] {
                map[key] = SportProgress(from: sp)
            }
        }
    }

    func progress(for sport: String) -> SportProgress {
        map[sport.lowercased()] ?? SportProgress()
    }

    mutating func setProgress(_ p: SportProgress, for sport: String) {
        map[sport.lowercased()] = p
    }

    func toDict() -> [String: Any] {
        map.mapValues { $0.toDict() }
    }
}

struct SportProgress: CoachMemorySection {
    var currentLevel: String?
    var abilities: [String] = []
    var limitations: [Limitation] = []
    var injuriesAffecting: [InjuryImpact] = []
    var currentFocus: String?
    var maxContinuous: String?
    var equipment: [String] = []
    var notes: String?
    /// Strength only — read through `strengthProfile`.
    var trainingPlace: String?
    var excludedAreas: [String] = []

    init() {}

    var strengthProfile: StrengthProfile {
        StrengthProfile(place: trainingPlace.flatMap(StrengthProfile.Place.init(rawValue:)),
                        excludedAreas: Set(excludedAreas.compactMap(StrengthProfile.Area.init(rawValue:))))
    }

    init(from d: [String: Any]) {
        currentLevel = d["current_level"] as? String
        abilities = d["abilities"] as? [String] ?? []
        limitations = (d["limitations"] as? [[String: Any]] ?? []).compactMap(Limitation.init(from:))
        injuriesAffecting = (d["injuries_affecting"] as? [[String: Any]] ?? []).compactMap(InjuryImpact.init(from:))
        currentFocus = d["current_focus"] as? String
        maxContinuous = d["max_continuous"] as? String
        equipment = d["equipment"] as? [String] ?? []
        notes = d["notes"] as? String
        trainingPlace = d["training_place"] as? String
        excludedAreas = d["excluded_areas"] as? [String] ?? []
    }

    func toDict() -> [String: Any] {
        var d: [String: Any] = [
            "abilities": abilities,
            "limitations": limitations.map { $0.toDict() },
            "injuries_affecting": injuriesAffecting.map { $0.toDict() },
            "equipment": equipment
        ]
        if let v = currentLevel { d["current_level"] = v }
        if let v = currentFocus { d["current_focus"] = v }
        if let v = maxContinuous { d["max_continuous"] = v }
        if let v = notes { d["notes"] = v }
        if let v = trainingPlace { d["training_place"] = v }
        if !excludedAreas.isEmpty { d["excluded_areas"] = excludedAreas }
        return d
    }
}

extension StrengthProfile {
    /// The athlete's stored profile — what the picker and `get_exercises` filter by.
    @MainActor static var stored: StrengthProfile {
        TrainingDataStore.shared.coachSportProgress().progress(for: "strength").strengthProfile
    }
}

/// One binding entry of a sport's profile.
struct HardLimit: Equatable, Identifiable {
    enum Entry: Equatable {
        case limitation(Limitation), injury(InjuryImpact)

        var limitation: Limitation? { if case .limitation(let l) = self { l } else { nil } }
        var injury: InjuryImpact? { if case .injury(let i) = self { i } else { nil } }
    }

    let sport: SportFamily
    let entry: Entry

    var id: String {
        switch entry {
        case .limitation(let l): "\(sport.rawValue)-limitation-\(l.refId)"
        case .injury(let i): "\(sport.rawValue)-injury-\(i.refId)"
        }
    }
}

extension Array where Element: Equatable {
    /// Put `new` where `old` stands. An `old` that is gone was removed in the meantime, so
    /// `new` joins at the end; nil only removes. An entry never stands twice.
    mutating func replaceEntry(_ old: Element?, with new: Element?) {
        guard old != new else { return }
        let index = old.flatMap { firstIndex(of: $0) } ?? count
        let kept = self[..<index].filter { $0 != old && $0 != new }
        let rest = self[index...].filter { $0 != old && $0 != new }
        self = kept + (new.map { [$0] } ?? []) + rest
    }
}

nonisolated struct Limitation: Codable, Equatable {
    let item: String
    let reason: String?

    init(item: String, reason: String?) {
        self.item = item; self.reason = reason
    }

    init?(from d: [String: Any]) {
        guard let item = d["item"] as? String else { return nil }
        self.item = item
        reason = d["reason"] as? String
    }

    func toDict() -> [String: Any] {
        var d: [String: Any] = ["item": item]
        if let r = reason { d["reason"] = r }
        return d
    }

    var refId: String { MemoryRef.id(item + "|" + (reason ?? "")) }
}

nonisolated struct InjuryImpact: Codable, Equatable {
    let injury: String
    let impact: String

    init(injury: String, impact: String) {
        self.injury = injury; self.impact = impact
    }

    init?(from d: [String: Any]) {
        guard let i = d["injury"] as? String, let imp = d["impact"] as? String else { return nil }
        injury = i; impact = imp
    }

    func toDict() -> [String: Any] { ["injury": injury, "impact": impact] }

    var refId: String { MemoryRef.id(injury + "|" + impact) }
}

// MARK: - Removal handles

/// Stable, token-cheap removal handles for profile entries: a 4-hex-char FNV-1a
/// hash of the entry's content, rendered as "[ab12]" next to each removable item
/// in the prompt context and accepted by the remove_* tool fields. Content-derived,
/// so a handle never shifts when other entries are added or removed — no get
/// round-trip before a remove.
nonisolated enum MemoryRef {
    static func id(_ text: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return String(format: "%04x", (hash >> 16) ^ (hash & 0xFFFF))
    }
}

nonisolated struct FeedbackEntry: Identifiable {
    /// The stored row's id.
    let id: String
    let date: Date
    var category: String
    var feedback: String

    /// The categories `update_athlete_profile` documents, after the default one.
    static let categories = ["general", "schedule", "intensity", "recovery", "injury", "progress"]

    init(id: String = UUID().uuidString, date: Date, category: String, feedback: String) {
        self.id = id; self.date = date; self.category = category; self.feedback = feedback
    }

    init?(from d: [String: Any]) {
        guard let fb = d["feedback"] as? String else { return nil }
        id = UUID().uuidString
        feedback = fb
        category = d["category"] as? String ?? "general"
        if let dateStr = d["date"] as? String,
           let d = ISO8601DateFormatter().date(from: dateStr) {
            date = d
        } else {
            date = Date()
        }
    }

    func toDict() -> [String: Any] {
        [
            "date": ISO8601DateFormatter().string(from: date),
            "category": category,
            "feedback": feedback
        ]
    }
}
