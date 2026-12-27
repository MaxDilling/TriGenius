import Foundation

// MARK: - Training context: the athlete's own sessions as short text
//
// What the coach needs next to its knowledge when it writes a session: how the last
// ones were built and what is already on the plan. `read_knowledge` appends it to the
// topics that lead to a workout, so the prompt frozen at the start of a conversation
// never has to carry it. Plain lines rather than JSON: a structured session is one line.

@MainActor
enum TrainingContext {

    static let recentCount = 4
    /// How a session the app lightened (`Deload`) is marked for the coach.
    static let lighterMark = "lighter recovery-week version, not the base for progression"
    /// Older sessions say nothing about where the athlete stands.
    private static let recentDays = 120

    /// The section `read_knowledge` appends for `topic`: a sport's own sessions, every
    /// sport's for "workouts"; nil for a topic no session is written from.
    static func section(forTopic topic: String, store: TrainingDataStore = .shared, now: Date = .now) -> String? {
        let family: SportFamily?
        switch topic {
        case "workouts": family = nil
        case "cycling": family = .bike
        case "running": family = .run
        case "swimming": family = .swim
        case "strength": family = .strength
        default: return nil
        }
        let recent = recentLines(family: family, store: store, now: now)
        let planned = plannedLines(store: store, now: now)
        guard !recent.isEmpty || !planned.isEmpty else { return nil }
        let sport = family.map { "\($0.coachName) " } ?? ""
        return """
            ---

            # THIS ATHLETE NOW (from the app, not general knowledge)

            ## Last completed \(sport)sessions, newest first
            \(recent.isEmpty ? "none in the last \(recentDays) days" : recent.joined(separator: "\n"))

            ## Already planned in the next 7 days, all sports
            \(planned.isEmpty ? "nothing" : planned.joined(separator: "\n"))

            ## How to use this for the next session
            - Start from the last session with the same purpose and change ONE thing: one more repeat, OR longer repeats, OR a slightly higher target. Never two at once.
            - Never start from a session marked `\(lighterMark)`: the app cut it on purpose. Start from the last one without that mark.
            - Same or less if that session was cut short, or was rated RPE 9–10 or feel 1–2.
            - No hard session on the day before or after another hard one.
            - `plan` is what was prescribed, not what was done. For how a session was really executed, call `analyze_workout`.
            """
    }

    // MARK: Lines

    /// The last `recentCount` sessions; one the app lightened comes on top of them, so that
    /// after a recovery week there is still a full one to build on.
    static func recentLines(family: SportFamily?, store: TrainingDataStore, now: Date) -> [String] {
        var lines: [String] = []
        var full = 0
        for record in store.activities(since: Calendar.current.date(byAdding: .day, value: -recentDays, to: now))
        where family == nil || record.family == family {
            guard full < recentCount else { break }
            let isLighter = record.deload == .applied
            if !isLighter { full += 1 }
            lines.append(line(details: record.details, tss: record.tss, date: record.date, stepsJSON: record.isPlanned ? record.stepsJSON : "",
                              isLighter: isLighter, thresholds: store.latestSnapshot()))
        }
        return lines
    }

    static func plannedLines(store: TrainingDataStore, now: Date) -> [String] {
        let today = Calendar.current.startOfDay(for: now)
        let end = Calendar.current.date(byAdding: .day, value: 6, to: today) ?? today
        return store.asExpected(store.openScheduledWorkouts(from: today, to: end)).filter { !$0.isAdaptiveSuggestion }.map { plan in
            var parts = [day(plan.date), plan.name, plan.family.coachName]
            if plan.plannedDurationMinutes > 0 { parts.append("\(Int(plan.plannedDurationMinutes.rounded())) min") }
            if plan.family != .strength, plan.resolvedTargetTSS > 0 { parts.append("TSS \(Int(plan.resolvedTargetTSS.rounded()))") }
            if plan.raceLoad != nil { parts.append("RACE") }
            if plan.isRecurring { parts.append("recurring") }
            if plan.deload == .applied { parts.append(lighterMark) }
            return "- " + parts.joined(separator: " · ")
        }
    }

    /// One completed session: its key figures and, below, how it was built.
    static func line(details: [String: Any], tss: Double?, date: Date, stepsJSON: String, isLighter: Bool = false,
                     thresholds: PerformanceSnapshot) -> String {
        let summary = CoachActivityProjection.summary(details, tss: tss, tssBasis: nil)
        let family = SportFamily(sportKey: details["sport"] as? String ?? "")
        var parts = [day(date), summary["name"] as? String ?? family.coachName, family.coachName]
        func add(_ key: String, _ text: (Double) -> String) {
            if let value = Coerce.double(summary[key]), value > 0 { parts.append(text(value)) }
        }
        add("duration_minutes") { "\(Int($0.rounded())) min" }
        add("distance_km") { String(format: "%g km", ($0 * 10).rounded() / 10) }
        if family != .strength { add("tss") { "TSS \(Int($0.rounded()))" } }
        add("hard_sets") { "\(Int($0)) hard sets" }
        add("avg_hr") { "avg HR \(Int($0.rounded()))" }
        add("rpe") { "RPE \(Int($0))/10" }
        add("feel") { "feel \(Int($0))/5" }
        if isLighter { parts.append(lighterMark) }

        var lines = ["- " + parts.joined(separator: " · ")]
        if let exercises = (summary["strength"] as? [String: Any])?["exercises"] as? [String] {
            lines.append("  done: " + exercises.joined(separator: "; "))
        } else if let plan = PlannedWorkoutStructure.make(stepsJSON: stepsJSON, family: family, thresholds: thresholds) {
            lines.append("  plan: " + structure(plan))
        }
        if let intervals = (details["swimming"] as? [String: Any])?["intervals"] as? [[String: Any]] {
            let sets = swimSets(intervals)
            if !sets.isEmpty { lines.append("  done: " + sets) }
        }
        if let zones = zones(details) { lines.append("  \(zones)") }
        if let note = summary["notes"] as? String, !note.isEmpty { lines.append("  athlete's note: \(note.prefix(160))") }
        return lines.joined(separator: "\n")
    }

    /// "warmup 10', 3× (interval 12' 250–265 W + recovery 4'), cooldown 10'".
    static func structure(_ plan: PlannedWorkoutStructure) -> String {
        func leaf(_ step: PlannedStepLeaf) -> String {
            [step.typeKey, PlannedWorkoutFormat.abbrev(step), plan.targetText(step)].compactMap { $0 }.joined(separator: " ")
        }
        return plan.steps.map { step in
            let body = step.steps.map(leaf).joined(separator: " + ")
            return step.isGroup ? "\(step.repeatCount)× (\(body))" : body
        }.joined(separator: ", ")
    }

    /// A swim's recorded intervals, equal ones in a row counted: "400 m, 8×50 m".
    static func swimSets(_ intervals: [[String: Any]]) -> String {
        var sets: [(meters: Int, count: Int)] = []
        for interval in intervals where interval["is_rest"] as? Bool != true {
            guard let meters = Coerce.double(interval["distance_m"]).map({ Int($0.rounded()) }), meters > 0 else { continue }
            if sets.last?.meters == meters { sets[sets.count - 1].count += 1 } else { sets.append((meters, 1)) }
        }
        return sets.map { $0.count > 1 ? "\($0.count)×\($0.meters) m" : "\($0.meters) m" }.joined(separator: ", ")
    }

    /// Time in zone from the closest measure of effort the session has: power, pace, heart rate.
    static func zones(_ details: [String: Any]) -> String? {
        for metric in [ZoneMetric.power, .pace, .heartRate] {
            let path = metric.detailsPath
            let holder = path.section.map { details[$0] as? [String: Any] ?? [:] } ?? details
            guard let seconds = holder[path.seconds] as? [String: Any] else { continue }
            let minutes = (1...5).compactMap { zone -> String? in
                guard let s = Coerce.double(seconds["z\(zone)"]), s >= 30 else { return nil }
                return "Z\(zone) \(Int((s / 60).rounded()))"
            }
            if !minutes.isEmpty { return "minutes per \(metric.displayName.lowercased()) zone: " + minutes.joined(separator: ", ") }
        }
        return nil
    }

    /// "2026-12-27 Sun"
    static func day(_ date: Date) -> String {
        "\(DateFormatter.ymd.string(from: date)) \(date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US")).weekday(.abbreviated)))"
    }
}
