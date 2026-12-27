import Foundation

// MARK: - Profile Tool Handler

@MainActor
final class ProfileToolHandler: CoachToolHandler {
    /// The tools that write `CoachMemory`.
    static let writes: Set = ["update_athlete_profile", "update_sport_profile"]

    private let memory: CoachMemory

    init(memory: CoachMemory) {
        self.memory = memory
    }

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "update_athlete_profile",
                description: "Persist general athlete facts in long-term memory: identity, goals, sports, weekly structure, training preferences and feedback. Sport-specific facts (abilities, limitations, injuries, equipment) go through update_sport_profile instead. remove_* fields take the [xxxx] id shown next to the entry in your athlete context.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "name": ["type": "string", "description": "Athlete name."],
                        "add_goal": ["type": "string", "description": "Goal to add."],
                        "remove_goal": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the goal to remove."],
                        "motivation": ["type": "string", "description": "The why behind the goals (e.g. \"first triathlon, racing with friends\"). Replaces the stored motivation."],
                        "max_weekly_hours": ["type": "integer", "description": "Maximum training hours per week."],
                        "sports": ["type": "array", "items": ["type": "string", "enum": SportFamily.selectable.map(\.coachName)], "description": "EVERY sport the athlete trains, at least one. Replaces the stored list: to add or drop one sport, send the full new list. Each listed sport gets a weekly target, strength in hard sets; when a season plan exists already, strength joins it only once the athlete includes it in the app. Only what the athlete said or confirmed."],
                        "preferred_rest_day": ["type": "string", "description": "Preferred rest day."],
                        "long_run_day": Self.longDaySchema("run"),
                        "long_ride_day": Self.longDaySchema("ride"),
                        "add_preference": ["type": "string", "description": "Training like/dislike or arrangement to honor by default, prefixed with the sport where relevant (e.g. \"Run: likes strides on easy runs\", \"prefers not to train in the morning\")."],
                        "remove_preference": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the preference to remove."],
                        "feedback": ["type": "string", "description": "Athlete feedback to record."],
                        "feedback_category": ["type": "string", "description": "Feedback category: schedule, intensity, recovery, injury, or progress."]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "update_sport_profile",
                description: "Persist sport-specific athlete facts: level, focus, abilities, equipment, limitations and injuries. A limitation or injury is a HARD LIMIT (binding); a like/dislike belongs in update_athlete_profile's add_preference instead. To update an existing limitation/injury, remove it by id and add the new wording in the same call. remove_* fields take the [xxxx] id shown next to the entry in your athlete context.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "sport": [
                            "type": "string",
                            "enum": ["swimming", "cycling", "running", "strength"],
                            "description": "The sport to update."
                        ],
                        "level": ["type": "string", "description": "Sport level: beginner, intermediate, or advanced."],
                        "focus": ["type": "string", "description": "Current training focus for the sport."],
                        "add_ability": ["type": "string", "description": "Ability the athlete has (e.g. \"freestyle (25m)\")."],
                        "add_equipment": ["type": "string", "description": "Equipment available for the sport."],
                        "longest_effort": ["type": "string", "description": "Longest continuous effort in the sport so far, e.g. \"12 km\", \"3 hours\", \"800 m freestyle\". Not for strength. ONLY when the athlete states it in this conversation, never read off a workout. Replaces the stored one, \"\" clears it. Say in your reply what you changed."],
                        "notes": ["type": "string", "description": "What else the athlete wants remembered about the sport and no other field takes. ONLY when the athlete says it in this conversation. Replaces the WHOLE stored note (\"notes:\" in SPORT NOTES): send everything that stays plus the new part, \"\" clears it. Say in your reply what you changed."],
                        "add_limitation": ["type": "string", "description": "Binding limitation to persist (a can't-do or must-not)."],
                        "limitation_reason": ["type": "string", "description": "Optional reason for the limitation."],
                        "remove_limitation": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the limitation to remove."],
                        "add_injury": ["type": "string", "description": "Injury affecting the sport. Requires injury_impact."],
                        "injury_impact": ["type": "string", "description": "How the injury constrains training right now."],
                        "remove_injury": ["type": "string", "description": "Id ([xxxx] in the athlete context) of the injury entry to remove (resolved, or replaced by an updated entry)."],
                        "training_place": ["type": "string", "enum": StrengthProfile.Place.allCases.map(\.rawValue), "description": "Strength only: where the athlete trains — fixes the equipment get_exercises offers."],
                        "excluded_areas": ["type": "array", "items": ["type": "string", "enum": StrengthProfile.Area.allCases.map(\.rawValue)], "description": "Strength only: every area to work around, replacing the stored list ([] clears it). Removes the exercises loading it — exclusion only, never a diagnosis."]
                    ],
                    "required": ["sport"]
                ]
            ),
            ToolDefinition(
                name: "read_knowledge",
                description: "Read coaching knowledge files on specific topics: cycling, running, swimming, injuries, workouts, strength, or trainingplan. Always call this FIRST when answering sport-specific training questions, read the 'workouts' topic before building structured workouts with add_workouts, 'strength' before planning a gym session, and the 'trainingplan' topic before building or adjusting the season plan with set_atp/set_atp_event. A sport topic and 'workouts' end with how the athlete's last 4 sessions were built and what is planned for the next 7 days: build the next session from them.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "topic": [
                            "type": "string",
                            "enum": ["cycling", "running", "swimming", "injuries", "workouts", "strength", "trainingplan"],
                            "description": "The topic to read."
                        ]
                    ],
                    "required": ["topic"]
                ]
            )
        ]
    }

    private static func longDaySchema(_ session: String) -> [String: Any] {
        ["type": "string", "enum": WeekLayout.weekdayNames + ["any"],
         "description": "The weekday of the athlete's long \(session), \"any\" for no fixed day. ONLY when the athlete says so in this conversation, never from the days they happened to train on. Say in your reply what you changed."]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        switch name {
        case "update_athlete_profile":
            return updateProfile(arguments: arguments)
        case "update_sport_profile":
            return updateSportProfile(arguments: arguments)
        case "read_knowledge":
            let topic = arguments["topic"] as? String ?? ""
            return knowledgeSummary(for: topic)
        default:
            return "Unknown profile tool: \(name)"
        }
    }

    private func updateProfile(arguments: [String: Any]) -> String {
        var updates: [String] = []
        var errors: [String] = []

        if let name = arguments["name"] as? String {
            memory.updateProfile { $0.name = name }
            updates.append("name → \(name)")
        }
        if let goal = arguments["add_goal"] as? String {
            memory.updateProfile { p in
                if !p.goals.contains(goal) { p.goals.append(goal) }
            }
            updates.append("added goal: \(goal)")
        }
        if let ref = arguments["remove_goal"] as? String {
            if let goal = memory.userProfile.goals.first(where: { MemoryRef.id($0) == ref }) {
                memory.updateProfile { p in p.goals.removeAll { $0 == goal } }
                updates.append("removed goal: \(goal)")
            } else {
                errors.append("remove_goal: no goal with id [\(ref)]")
            }
        }
        if let motivation = arguments["motivation"] as? String {
            memory.updateProfile { $0.motivation = motivation }
            updates.append("motivation → \(motivation)")
        }
        if let hours = arguments["max_weekly_hours"] as? Int {
            memory.updateWeeklyStructure { $0.maxHours = hours }
            updates.append("max weekly hours → \(hours)")
        }
        if let raw = arguments["sports"] {
            let names = raw as? [String] ?? []
            let chosen = SportFamily.selectable.filter { names.contains($0.coachName) }
            if !chosen.isEmpty, chosen.count == Set(names).count {
                memory.chooseSports(Set(chosen))
                updates.append(memory.sportsLine)
            } else {
                errors.append("sports: a list with at least one of \(SportFamily.selectable.map(\.coachName).joined(separator: ", ")) — not saved")
            }
        }
        if let day = arguments["preferred_rest_day"] as? String {
            memory.updateWeeklyStructure { $0.preferredRestDay = day }
            updates.append("rest day → \(day)")
        }
        for (key, label, day) in [("long_run_day", "long run", \WeeklyStructure.longRunDay), ("long_ride_day", "long ride", \.longRideDay)] {
            guard let raw = arguments[key] as? String else { continue }
            let name = WeekLayout.weekdayName(stored: raw)
            if name != nil || raw.lowercased() == "any" {
                memory.updateWeeklyStructure { $0[keyPath: day] = name }
                updates.append("\(label) → \(name ?? "any day")")
            } else {
                errors.append("\(key): one of \(WeekLayout.weekdayNames.joined(separator: ", ")) or any — not saved")
            }
        }
        if let pref = arguments["add_preference"] as? String {
            memory.updatePreferences { p in
                if !p.trainingPreferences.contains(pref) { p.trainingPreferences.append(pref) }
            }
            updates.append("preference added: \(pref)")
        }
        if let ref = arguments["remove_preference"] as? String {
            if let pref = memory.preferences.trainingPreferences.first(where: { MemoryRef.id($0) == ref }) {
                memory.updatePreferences { p in p.trainingPreferences.removeAll { $0 == pref } }
                updates.append("preference removed: \(pref)")
            } else {
                errors.append("remove_preference: no preference with id [\(ref)]")
            }
        }
        if let fb = arguments["feedback"] as? String {
            let cat = arguments["feedback_category"] as? String ?? "general"
            memory.addFeedback(fb, category: cat)
            updates.append("feedback recorded")
        }
        return Self.report(updates: updates, errors: errors)
    }

    private func updateSportProfile(arguments: [String: Any]) -> String {
        guard let sport = arguments["sport"] as? String,
              ["swimming", "cycling", "running", "strength"].contains(sport) else {
            return "✗ Error: sport must be one of swimming, cycling, running, strength."
        }
        var updates: [String] = []
        var errors: [String] = []

        if let lvl = arguments["level"] as? String {
            memory.updateSportProgress(sport: sport) { $0.currentLevel = lvl }
            updates.append("level: \(lvl)")
        }
        if let focus = arguments["focus"] as? String {
            memory.updateSportProgress(sport: sport) { $0.currentFocus = focus }
            updates.append("focus: \(focus)")
        }
        if let ability = arguments["add_ability"] as? String {
            memory.updateSportProgress(sport: sport) { sp in
                if !sp.abilities.contains(ability) { sp.abilities.append(ability) }
            }
            updates.append("ability: \(ability)")
        }
        if let eq = arguments["add_equipment"] as? String {
            memory.updateSportProgress(sport: sport) { sp in
                if !sp.equipment.contains(eq) { sp.equipment.append(eq) }
            }
            updates.append("equipment: \(eq)")
        }
        if let longest = Self.entry(arguments["longest_effort"]) {
            if sport == "strength" {
                errors.append("longest_effort: not for strength — not saved")
            } else {
                memory.updateSportProgress(sport: sport) { $0.maxContinuous = longest }
                updates.append("longest effort: \(longest ?? "cleared")")
            }
        }
        if let notes = Self.entry(arguments["notes"]) {
            memory.updateSportProgress(sport: sport) { $0.notes = notes }
            updates.append("notes: \(notes ?? "cleared")")
        }
        if let lim = arguments["add_limitation"] as? String {
            let reason = arguments["limitation_reason"] as? String
            memory.updateSportProgress(sport: sport) { sp in
                var d: [String: Any] = ["item": lim]
                if let r = reason { d["reason"] = r }
                if let limitation = Limitation(from: d) { sp.limitations.append(limitation) }
            }
            updates.append("limitation: \(lim)")
        }
        if let ref = arguments["remove_limitation"] as? String {
            if let hit = memory.sportProgress.progress(for: sport).limitations.first(where: { $0.refId == ref }) {
                memory.updateSportProgress(sport: sport) { sp in sp.limitations.removeAll { $0.refId == ref } }
                updates.append("removed limitation: \(hit.item)")
            } else {
                errors.append("remove_limitation: no \(sport) limitation with id [\(ref)]")
            }
        }
        if let injury = arguments["add_injury"] as? String {
            if let impact = arguments["injury_impact"] as? String,
               let entry = InjuryImpact(from: ["injury": injury, "impact": impact]) {
                memory.updateSportProgress(sport: sport) { $0.injuriesAffecting.append(entry) }
                updates.append("injury: \(injury)")
            } else {
                errors.append("add_injury needs injury_impact — not saved")
            }
        }
        if let ref = arguments["remove_injury"] as? String {
            if let hit = memory.sportProgress.progress(for: sport).injuriesAffecting.first(where: { $0.refId == ref }) {
                memory.updateSportProgress(sport: sport) { sp in sp.injuriesAffecting.removeAll { $0.refId == ref } }
                updates.append("removed injury: \(hit.injury)")
            } else {
                errors.append("remove_injury: no \(sport) injury with id [\(ref)]")
            }
        }
        if let raw = arguments["training_place"] as? String {
            if sport == "strength", let place = StrengthProfile.Place(rawValue: raw) {
                memory.updateSportProgress(sport: sport) { $0.trainingPlace = place.rawValue }
                updates.append("trains at: \(place.label.lowercased())")
            } else {
                errors.append("training_place: strength only, one of \(StrengthProfile.Place.allCases.map(\.rawValue).joined(separator: ", "))")
            }
        }
        if let raw = arguments["excluded_areas"] as? [String] {
            let areas = raw.compactMap(StrengthProfile.Area.init(rawValue:))
            if sport == "strength", areas.count == raw.count {
                memory.updateSportProgress(sport: sport) { $0.excludedAreas = areas.map(\.rawValue) }
                updates.append("works around: \(areas.isEmpty ? "nothing" : areas.map(\.label).joined(separator: ", "))")
            } else {
                errors.append("excluded_areas: strength only, each one of \(StrengthProfile.Area.allCases.map(\.rawValue).joined(separator: ", "))")
            }
        }
        return Self.report(updates: updates.map { "[\(sport)] \($0)" }, errors: errors)
    }

    /// A free-text field as the notebook saves it: trimmed, an empty one clears the entry.
    /// nil when the coach didn't pass it.
    private static func entry(_ argument: Any?) -> String?? {
        (argument as? String).map { raw in
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    /// One result line per outcome: what saved, and — explicitly — what didn't.
    /// A silently dropped field is unrecoverable for the model, so every ignored
    /// or failed field is named.
    private static func report(updates: [String], errors: [String]) -> String {
        var lines: [String] = []
        if !updates.isEmpty { lines.append("✓ Saved: " + updates.joined(separator: ", ")) }
        if !errors.isEmpty { lines.append("✗ " + errors.joined(separator: "; ")) }
        return lines.isEmpty ? "No recognized fields provided — nothing saved." : lines.joined(separator: "\n")
    }

    /// Maps a topic to its knowledge file (in `Assets/Knowledge/`).
    private static let knowledgeFiles: [String: (resource: String, ext: String)] = [
        "cycling":  ("CYCLING",  "md"),
        "running":  ("RUNNING",  "md"),
        "swimming": ("SWIMMING", "md"),
        "injuries": ("INJURIES", "MD"),
        "workouts": ("WORKOUTS", "md"),
        "strength": ("STRENGTH", "md"),
        "trainingplan": ("TRAININGSPLAN", "md")
    ]

    private func knowledgeSummary(for topic: String) -> String {
        guard let entry = Self.knowledgeFiles[topic] else {
            let available = Self.knowledgeFiles.keys.sorted().joined(separator: ", ")
            return "Unknown topic: \(topic). Available: \(available)."
        }

        // Synchronized groups copy the .md files into the bundle's resource
        // root (flattened), so look them up by name without a subdirectory.
        guard let url = Bundle.main.url(forResource: entry.resource, withExtension: entry.ext),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return "Knowledge file \(entry.resource).\(entry.ext) is not bundled."
        }
        return [contents, TrainingContext.section(forTopic: topic)].compactMap { $0 }.joined(separator: "\n\n")
    }
}
