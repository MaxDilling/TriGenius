import Foundation

// MARK: - ATP tool handler
//
// The coach's window onto the Annual Training Plan (the deterministic season plan
// in SwiftData). Composable: `set_atp` sets the methodology/volume config,
// `set_atp_event`/`delete_atp_event` manage the season's races, and
// `pin_atp_week`/`unpin_atp_week` hold a specific week's load. After any change the
// engine re-periodizes; the coach supplies events + params, never weekly numbers.

@MainActor
final class ATPToolHandler: CoachToolHandler {

    private var store: TrainingDataStore { .shared }

    var definitions: [ToolDefinition] {
        let eventIDProp: [String: Any] = ["type": "string", "description": "The event's id (from get_atp)."]
        let weekProp: [String: Any] = ["type": "string", "description": "Any date within the target week (YYYY-MM-DD); snapped to that week's Monday."]
        return [
            ToolDefinition(
                name: "get_atp",
                description: "Read the Annual Training Plan (ATP) as JSON: methodology, events (with ids), pinned weeks, the current period + this week's TSS target, and the next A race's projected fitness (CTL) and form (TSB) on race morning — enough to discuss or adjust the season plan. `strength_in_plan: true` means every load and CTL of the plan counts strength too: `*_tss` values are then points (1 TSS = 1 point, 1 hard set = 3 points), `strength_share_percent` of them strength, and `week_target_hard_sets` is that part of this week as hard sets. `strength_in_plan: false` means they are endurance only. `projected_endurance_ctl` and `projected_form` are always endurance only, because only endurance decides a race; compare `target_ctl` with `projected_ctl`. Pass `detail: true` only when you need the full week-by-week upcoming schedule.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "detail": ["type": "boolean", "description": "Include the week-by-week upcoming schedule (default false)."]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "set_atp",
                description: "Set or update the ATP's season config (methodology + volume inputs). Call read_knowledge('trainingplan') first when seeding a new plan or choosing a methodology/ramp rate — it covers starting-CTL estimates, realistic volume ranges, and how to individualize recovery_cycle/max_ramp_rate. Merges with the running season's config — only the fields you pass change, and only from this week on: finished weeks keep the load and goal they had. When the athlete wants to start over from where they are now, or a new season with new goals, pass new_season: true. Does NOT touch events or week pins (use set_atp_event / pin_atp_week). methodology is required the first time. The engine re-periodizes from the config + events.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "methodology": ["type": "string", "enum": ["weekly_tss", "target_ctl"],
                                        "description": "weekly_tss: spread a season weekly-average load across the plan. target_ctl: back-solve the load so projected CTL reaches each A race's target_ctl."],
                        "new_season": ["type": "boolean", "description": "true starts a new season in the week of start_date (default: this week) from the athlete's actual fitness on that day. Fields you don't pass are taken over from the season before. The old season, its finished weeks and the streak stay as they are. Never in the past. Ask the athlete before you do this."],
                        "start_date": ["type": "string", "description": "Start of the season (YYYY-MM-DD). Only for a first plan, with new_season, or for a season that has not started yet. Defaults to today."],
                        "recovery_cycle": ["type": "integer", "description": "An easier recovery week every N weeks (3 or 4)."],
                        "weekly_average_tss": ["type": "number", "description": "Season average weekly load (weekly_tss methodology). With strength_in_plan it includes the strength points: endurance TSS / (1 - strength share)."],
                        "max_ramp_rate": ["type": "number", "description": "Max sustainable weekly CTL increase (target_ctl methodology). The plan never ramps faster: a target_ctl that would need more is missed, see `missed_targets` in get_atp."],
                        "starting_ctl": ["type": "number", "description": "Seed CTL at the start date; the total with strength_in_plan, else the endurance part. Omit to derive it from the athlete's actual fitness. Can't be changed once a season is under way."]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "set_atp_event",
                description: "Add a race/event (omit event_id) or update an existing one (pass its event_id from get_atp). On update, only the fields you pass change. The engine re-periodizes around A/B events. Every event also appears as a planned race workout (get_workouts) whose expected TSS counts toward its week — derived from the legs, goal times and effort.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "event_id": ["type": "string", "description": "Omit to add a new event; pass an existing id (from get_atp) to update it."],
                        "name": ["type": "string", "description": "Event name."],
                        "date": ["type": "string", "description": "Event date (YYYY-MM-DD)."],
                        "event_type": ["type": "string", "enum": ATPEventType.allCases.map(\.rawValue),
                                       "description": "Discipline-scoped event type (e.g. marathon, tri_olympic, road_race)."],
                        "priority": ["type": "string", "enum": ["A", "B", "C"],
                                     "description": "A = goal race (anchors periodization + taper), B = secondary, C = training race (ignored by the engine). The engine doesn't validate A-race spacing — read_knowledge('trainingplan') before adding a second A event close to an existing one."],
                        "target_ctl": ["type": "number", "description": "Target fitness (CTL) on race day (target_ctl methodology). With strength_in_plan it is the total: wanted endurance CTL / (1 - strength share). Without, the endurance part."],
                        "notes": ["type": "string", "description": "Optional free-text context for the coach."],
                        "start_time": ["type": "string", "description": "Race start time (HH:MM, 24 h)."],
                        "effort": ["type": "string", "enum": RaceEffort.allCases.map(\.rawValue),
                                   "description": "How hard the athlete means to race: race = all out, controlled = held back (a training race), easy = just jogging along. Default race."],
                        "legs": [
                            "type": "array",
                            "description": "The race's legs in race order — a triathlon exactly swim, bike, run; a running race one run leg; a cycling race one bike leg; other one other leg. Replaces all legs. Omit to keep them (a new event or a changed event_type starts from the type's standard distances).",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "sport": ["type": "string", "enum": ["swim", "bike", "run", "other"]],
                                    "distance_km": ["type": "number", "description": "Leg distance in km (swim too, e.g. 1.5)."],
                                    "goal_time": ["type": "string", "description": "Optional goal time for this leg as H:MM:SS, e.g. 1:45:00."],
                                    "intensity_factor": ["type": "number", "description": "Optional intended IF for this leg (e.g. 0.75). Only when the athlete states it — otherwise the goal time and effort set it."]
                                ],
                                "required": ["sport"]
                            ]
                        ]
                    ],
                    "required": []
                ]
            ),
            ToolDefinition(
                name: "delete_atp_event",
                description: "Remove an event from the ATP by its id (from get_atp). The engine re-periodizes.",
                parameters: ["type": "object", "properties": ["event_id": eventIDProp], "required": ["event_id"]]
            ),
            ToolDefinition(
                name: "pin_atp_week",
                description: "Hold a specific week's load as a hard manual override the engine must honour (e.g. a known light week or a deliberate big block). tss 0 = a rest / vacation week. Overwrites any existing pin for that week.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "week": weekProp,
                        "tss": ["type": "number", "description": "The weekly load to lock in (0 = rest/vacation): points of all sports with strength_in_plan, else endurance TSS."]
                    ],
                    "required": ["week", "tss"]
                ]
            ),
            ToolDefinition(
                name: "unpin_atp_week",
                description: "Remove a week's pin so the engine solves that week freely again.",
                parameters: ["type": "object", "properties": ["week": weekProp], "required": ["week"]]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        switch name {
        case "get_atp": return Self.reportJSON(detailed: arguments["detail"] as? Bool ?? false)
        case "set_atp": return setConfig(arguments)
        case "set_atp_event": return setEvent(arguments)
        case "delete_atp_event": return deleteEvent(arguments)
        case "pin_atp_week": return pinWeek(arguments)
        case "unpin_atp_week": return unpinWeek(arguments)
        default: return "Unknown ATP tool: \(name)"
        }
    }

    // MARK: set_atp (config, merge-update)

    private func setConfig(_ args: [String: Any]) -> String {
        let existing = store.atpParams()
        let isNew = existing == nil || args["new_season"] as? Bool == true
        let isUnderWay = existing.map { TrainingVolume.weekStart(of: $0.startDate) < TrainingVolume.weekStart(of: .now) } ?? false
        if !isNew, isUnderWay, args["start_date"] != nil || args["starting_ctl"] != nil {
            return "The season is under way, so its start_date and starting_ctl can't change. Pass new_season: true to start a new one."
        }

        let methodologyToken = Coerce.token(Coerce.string(args["methodology"]))
        if !methodologyToken.isEmpty && ATPMethodology(rawValue: methodologyToken) == nil {
            return "Invalid methodology — use weekly_tss or target_ctl."
        }
        guard let methodology = ATPMethodology(rawValue: methodologyToken) ?? existing?.methodology else {
            return "Set a methodology (weekly_tss or target_ctl) when first creating the ATP."
        }

        let weeklyAvg = Coerce.double(args["weekly_average_tss"]) ?? existing?.weeklyAverageTSS ?? 0
        if methodology == .weeklyTSS && weeklyAvg <= 0 {
            return "weekly_tss methodology needs a weekly_average_tss greater than 0."
        }
        var cycle = Coerce.int(args["recovery_cycle"]) ?? existing?.recoveryCycle ?? 4
        cycle = min(4, max(3, cycle))

        let params = ATPParams(
            startDate: Self.parseDay(Coerce.string(args["start_date"])) ?? (isNew ? nil : existing?.startDate) ?? Calendar.current.startOfDay(for: Date()),
            startingCTL: Coerce.double(args["starting_ctl"]) ?? (isNew ? nil : existing?.startingCTL),
            methodology: methodology,
            recoveryCycle: cycle,
            maxRampRate: Coerce.double(args["max_ramp_rate"]) ?? existing?.maxRampRate ?? 7,
            weeklyAverageTSS: weeklyAvg,
            id: existing?.id ?? ATPConfig.firstID)
        guard let existing, isNew else {
            store.saveATPParams(params)
            return Self.reportJSON(message: "ATP config saved.")
        }
        guard TrainingVolume.weekStart(of: params.startDate) >= TrainingVolume.weekStart(of: .now) else {
            return "A new season can't start in the past."
        }
        store.startATPSeason(params)
        return Self.reportJSON(message: "New season started. The season from \(Self.iso(existing.startDate)) ends before it.")
    }

    // MARK: set_atp_event (upsert, merge-update)

    private func setEvent(_ args: [String: Any]) -> String {
        let id = Coerce.string(args["event_id"])
        let existing = id.flatMap { eid in store.atpEvents().first { $0.id == eid } }

        let typeToken = Coerce.token(Coerce.string(args["event_type"]))
        if !typeToken.isEmpty && ATPEventType(rawValue: typeToken) == nil {
            return "Invalid event_type. Valid values: \(ATPEventType.allCases.map(\.rawValue).joined(separator: ", "))."
        }
        let prioToken = (Coerce.string(args["priority"]) ?? "").uppercased()
        if !prioToken.isEmpty && ATPEventPriority(rawValue: prioToken) == nil {
            return "Invalid priority — use A, B or C."
        }

        let name = Coerce.string(args["name"]) ?? existing?.name
        let date = Self.parseDay(Coerce.string(args["date"])) ?? existing?.date
        let type = ATPEventType(rawValue: typeToken) ?? existing?.eventType
        let prio = ATPEventPriority(rawValue: prioToken) ?? existing?.priority
        guard let name, !name.isEmpty, let date, let type, let prio else {
            return "A new event needs name, date, event_type and priority."
        }

        let effortToken = Coerce.token(Coerce.string(args["effort"]))
        if !effortToken.isEmpty && RaceEffort(rawValue: effortToken) == nil {
            return "Invalid effort — use race, controlled or easy."
        }
        var startMinute = existing?.startMinute
        if let time = Coerce.string(args["start_time"]) {
            guard let minutes = RaceLeg.minutes(fromClock: time), minutes < 24 * 60 else { return "Invalid start_time — use HH:MM." }
            startMinute = Int(minutes)
        }
        let legs: [RaceLeg]
        if let raw = args["legs"] as? [[String: Any]] {
            switch Self.parseLegs(raw, type: type) {
            case .success(let parsed): legs = parsed
            case .failure(let error): return error.message
            }
        } else {
            legs = existing.flatMap { $0.eventType == type ? $0.legs : nil } ?? type.defaultLegs
        }

        let event = ATPEventInput(
            id: existing?.id ?? id ?? newEventID(),
            name: name, date: date, eventType: type, priority: prio,
            targetCTL: Coerce.double(args["target_ctl"]) ?? existing?.targetCTL,
            notes: Coerce.string(args["notes"]) ?? existing?.notes ?? "",
            startMinute: startMinute,
            effort: RaceEffort(rawValue: effortToken) ?? existing?.effort ?? .race,
            legs: legs)
        store.upsertATPEvent(event)
        var message = "\(existing == nil ? "Event added" : "Event updated") (id \(event.id))."
        let off = store.coachWeeklyStructure().switchedOff(in: legs).map(\.coachName)
        if !off.isEmpty {
            message += " This race includes sports the athlete has not chosen, so they get no weekly target: \(off.joined(separator: ", ")). Tell the athlete and ask whether to add them; only after a yes, call update_athlete_profile with the full `sports` list."
        }
        return Self.reportJSON(message: message)
    }

    private struct LegError: Error { let message: String }

    /// Validate the coach's `legs` against the event type's leg sports, in order.
    private static func parseLegs(_ raw: [[String: Any]], type: ATPEventType) -> Result<[RaceLeg], LegError> {
        let sports = type.defaultLegs.map(\.sport)
        guard raw.map({ SportFamily(rawValue: Coerce.token(Coerce.string($0["sport"]))) }) == sports.map(Optional.some) else {
            return .failure(LegError(message: "legs for \(type.rawValue) must be exactly: \(sports.map(\.rawValue).joined(separator: ", "))."))
        }
        var legs: [RaceLeg] = []
        for (sport, dict) in zip(sports, raw) {
            var leg = RaceLeg(sport: sport, distanceMeters: max(0, (Coerce.double(dict["distance_km"]) ?? 0) * 1000))
            if let goal = Coerce.string(dict["goal_time"]) {
                guard let minutes = RaceLeg.minutes(fromClock: goal), minutes > 0 else {
                    return .failure(LegError(message: "Invalid goal_time '\(goal)' — use H:MM:SS."))
                }
                leg.goalMinutes = minutes
            }
            if let factor = Coerce.double(dict["intensity_factor"]) {
                guard TSSConstants.ifRange.contains(factor) else {
                    return .failure(LegError(message: "intensity_factor must lie within \(TSSConstants.ifRange.lowerBound)–\(TSSConstants.ifRange.upperBound)."))
                }
                leg.intensityFactor = factor
            }
            legs.append(leg)
        }
        return .success(legs)
    }

    /// A short, token-cheap event id (6 chars, a–z0–9), unique among current events.
    private func newEventID() -> String {
        let existing = Set(store.atpEvents().map(\.id))
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        while true {
            let id = String((0..<6).map { _ in chars.randomElement()! })
            if !existing.contains(id) { return id }
        }
    }

    private func deleteEvent(_ args: [String: Any]) -> String {
        guard let id = Coerce.string(args["event_id"]), !id.isEmpty else { return "Provide the event_id to delete." }
        guard store.atpEvents().contains(where: { $0.id == id }) else { return "No event with id \(id)." }
        store.deleteATPEvent(id: id)
        return Self.reportJSON(message: "Event deleted.")
    }

    // MARK: week pins

    private func pinWeek(_ args: [String: Any]) -> String {
        guard let week = Self.parseDay(Coerce.string(args["week"])) else { return "Provide a valid week date (YYYY-MM-DD)." }
        guard let tss = Coerce.double(args["tss"]), tss >= 0 else { return "Provide a non-negative tss to pin." }
        guard !Self.isFinished(week) else { return Self.finishedMessage }
        store.setATPOverride(weekStart: week, pinnedTSS: tss.rounded())
        return Self.reportJSON(message: "Week of \(Self.iso(TrainingVolume.weekStart(of: week))) pinned to \(Int(tss.rounded())) \(store.coachWeeklyStructure().countsStrength ? "points" : "TSS").")
    }

    private func unpinWeek(_ args: [String: Any]) -> String {
        guard let week = Self.parseDay(Coerce.string(args["week"])) else { return "Provide a valid week date (YYYY-MM-DD)." }
        guard !Self.isFinished(week) else { return Self.finishedMessage }
        store.clearATPOverride(weekStart: week)
        return Self.reportJSON(message: "Week of \(Self.iso(TrainingVolume.weekStart(of: week))) unpinned.")
    }

    private static let finishedMessage = "That week is finished and stays as it was planned. Only this week and later ones can be pinned."

    private static func isFinished(_ day: Date) -> Bool {
        TrainingVolume.weekStart(of: day) < TrainingVolume.weekStart(of: .now)
    }

    // MARK: Reports

    /// The compact ATP section injected into the system prompt each turn (prose, no ids —
    /// the coach calls get_atp for ids + detail).
    static func promptSection() -> String {
        guard let params = TrainingDataStore.shared.atpParams() else {
            return "=== ANNUAL TRAINING PLAN (ATP) ===\nNo ATP yet. Offer to build one: set_atp (methodology + volume) then set_atp_event for each race; the engine periodizes the weekly load and CTL."
        }
        guard let plan = ATPEngine.current() else {
            return "=== ANNUAL TRAINING PLAN (ATP) ===\nATP configured but not periodized — add at least one A/B race via set_atp_event."
        }
        return header(params: params, plan: plan, events: plan.events)
    }

    /// The full get_atp view as JSON, read straight from the store so events show their
    /// ids and pins are listed even before the plan periodizes. `message` carries a
    /// confirmation line back from the mutating tools.
    private static func reportJSON(message: String? = nil, detailed: Bool = false) -> String {
        let store = TrainingDataStore.shared
        let events = store.atpEvents().sorted { $0.date < $1.date }
        let pins = store.atpOverrides().sorted { $0.weekStart < $1.weekStart }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())

        var root: [String: Any] = [:]
        if let message { root["message"] = message }
        root["events"] = events.map(eventDict)
        if !pins.isEmpty {
            root["pinned_weeks"] = pins.map { p -> [String: Any] in
                ["week": iso(TrainingVolume.weekStart(of: p.weekStart)), "tss": Int(p.pinnedTSS), "rest": p.pinnedTSS == 0]
            }
        }

        guard let params = store.atpParams() else {
            root["configured"] = false
            return json(root)
        }
        root["configured"] = true
        root["methodology"] = params.methodology.rawValue
        root["recovery_cycle"] = params.recoveryCycle
        root["start_date"] = iso(params.startDate)
        let later = store.atpSeasons().filter { $0.startDate > params.startDate }
        if !later.isEmpty { root["next_seasons"] = later.map { iso($0.startDate) } }
        if let ctl = params.startingCTL { root["starting_ctl"] = Int(ctl.rounded()) }
        let strengthShare = store.coachWeeklyStructure().strengthShare
        root["strength_in_plan"] = strengthShare != nil
        if let strengthShare { root["strength_share_percent"] = Int((strengthShare * 100).rounded()) }
        switch params.methodology {
        case .weeklyTSS: root["weekly_average_tss"] = Int(params.weeklyAverageTSS)
        case .targetCTL: root["max_ramp_rate"] = Int(params.maxRampRate)
        }

        if let plan = ATPEngine.current() {
            if let cur = plan.weeks.first(where: { today >= $0.weekStart && today <= weekEnd($0.weekStart) }) {
                var d: [String: Any] = ["period": cur.period.label, "period_week": cur.periodWeekIndex, "recovery_week": cur.isRecovery, "week_target_tss": Int(cur.plannedTSS)]
                d["week_target_hard_sets"] = hardSets(cur, plan)
                root["current"] = d
            }
            if let a = events.first(where: { $0.priority == .a && $0.date >= today }) {
                let wks = max(0, cal.dateComponents([.weekOfYear], from: today, to: a.date).weekOfYear ?? 0)
                var d: [String: Any] = ["event_id": a.id, "name": a.name, "date": iso(a.date), "weeks_out": wks]
                if let t = a.targetCTL { d["target_ctl"] = Int(t) }
                if let morning = plan.raceMorning(a) {
                    d["projected_ctl"] = Int(morning.ctl.rounded())
                    if plan.countsStrength { d["projected_endurance_ctl"] = Int(morning.endurance.ctl.rounded()) }
                    d["projected_form"] = Int(morning.endurance.tsb.rounded())
                }
                root["next_a_race"] = d
            }
            let warn = plan.rampWarnings(asOf: today).count
            if warn > 0 { root["ramp_warnings"] = warn }
            if !plan.missedTargets.isEmpty {
                root["missed_targets"] = plan.missedTargets.map { missed -> [String: Any] in
                    ["event_id": missed.event.id, "target_ctl": Int(missed.event.targetCTL ?? 0), "projected_ctl": Int(missed.ctl.rounded()),
                     "reason": "max_ramp_rate or pinned weeks leave too little time"]
                }
            }
            if detailed {
                let upcoming = plan.weeks.filter { $0.weekStart >= (cal.date(byAdding: .weekOfYear, value: -1, to: today) ?? today) }.prefix(8)
                root["upcoming_weeks"] = upcoming.map { w -> [String: Any] in
                    var d: [String: Any] = ["week": iso(w.weekStart), "period": w.period.label, "recovery_week": w.isRecovery, "planned_tss": Int(w.plannedTSS),
                                            "delta_ctl": (w.rampRate * 10).rounded() / 10, "pinned": w.pinned, "ramp_exceeded": w.rampExceeded]
                    d["planned_hard_sets"] = hardSets(w, plan)
                    return d
                }
            }
        }
        return json(root)
    }

    /// Strength's part of a week's load; a race in it is endurance. Nil for a plan without strength.
    private static func hardSets(_ week: ATPWeekPlan, _ plan: ATPPlan) -> Int? {
        plan.strengthShare.map { StrengthPoints.sets(max(0, week.plannedTSS - (week.race?.tss ?? 0)) * $0) }
    }

    private static func eventDict(_ e: ATPEventInput) -> [String: Any] {
        var d: [String: Any] = ["event_id": e.id, "name": e.name, "date": iso(e.date), "priority": e.priority.rawValue,
                                "discipline": e.eventType.discipline.rawValue, "event_type": e.eventType.rawValue]
        if let t = e.targetCTL { d["target_ctl"] = Int(t) }
        if !e.notes.isEmpty { d["notes"] = e.notes }
        if let m = e.startMinute { d["start_time"] = MinuteOfDay.format(m) }
        d["effort"] = e.effort.rawValue
        let loads = TrainingDataStore.shared.raceLoad(e)
        d["legs"] = zip(e.legs, loads).map { leg, load -> [String: Any] in
            var l: [String: Any] = ["sport": leg.sport.rawValue, "distance_km": leg.distanceMeters / 1000,
                                    "expected_time": RaceLeg.clock(minutes: load.minutes), "expected_tss": Int(load.tss.rounded()),
                                    "intensity_factor": (load.intensityFactor * 100).rounded() / 100]
            if let speed = load.bikeSpeed {
                l["expected_speed_kmh"] = (load.kilometersPerHour * 10).rounded() / 10
                l["speed_source"] = speed.label
            }
            if let g = leg.goalMinutes { l["goal_time"] = RaceLeg.clock(minutes: g) }
            return l
        }
        d["expected_tss"] = Int(loads.reduce(0) { $0 + $1.tss }.rounded())
        return d
    }

    private static func json(_ obj: [String: Any]) -> String { String(compactJSON: obj) }

    // MARK: Formatting (system-prompt section)

    private static func header(params: ATPParams, plan: ATPPlan, events: [ATPEventInput]) -> String {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        var lines = ["=== ANNUAL TRAINING PLAN (ATP) ==="]

        switch params.methodology {
        case .weeklyTSS: lines.append("Methodology: weekly load (season average \(Int(params.weeklyAverageTSS)) \(plan.loadUnit)/wk).")
        case .targetCTL: lines.append("Methodology: Target CTL (max ramp \(Int(params.maxRampRate)) CTL/wk).")
        }
        if let share = plan.strengthShare {
            lines.append("Every load and CTL here counts strength too (\(Int((share * 100).rounded())) % of the load), in points: 1 TSS = 1 point, 1 hard set = 3 points.")
        }
        lines.append("Recovery week every \(params.recoveryCycle) weeks.")

        if let cur = plan.weeks.first(where: { today >= $0.weekStart && today <= weekEnd($0.weekStart) }) {
            lines.append("Current period: \(cur.period.label) (week \(cur.periodWeekIndex)) — this week's target \(Int(cur.plannedTSS)) \(plan.loadUnit)\(hardSets(cur, plan).map { ", of them \($0) hard sets of strength" } ?? "").")
        }
        if let a = events.filter({ $0.priority == .a && $0.date >= today }).sorted(by: { $0.date < $1.date }).first {
            let days = max(0, cal.dateComponents([.day], from: today, to: a.date).day ?? 0)
            let countdown = days < 14
                ? "\(days) day\(days == 1 ? "" : "s") out"
                : "\(days / 7) wks out"
            var s = "Next A race: \(a.name) on \(iso(a.date)) (\(countdown))"
            if let t = a.targetCTL { s += ", target CTL \(Int(t))" }
            if let morning = plan.raceMorning(a) {
                s += ", projected on race morning: CTL \(Int(morning.ctl.rounded()))\(plan.countsStrength ? " (endurance \(Int(morning.endurance.ctl.rounded())))" : ""), \(plan.countsStrength ? "endurance " : "")form (TSB) \(Int(morning.endurance.tsb.rounded()))"
            }
            lines.append(s + ".")
        }

        // Past events stay in the store (get_atp shows them) but don't spend
        // prompt tokens — only what's ahead matters for coaching decisions.
        let upcoming = events.filter { $0.date >= today }.sorted { $0.date < $1.date }
        if !upcoming.isEmpty {
            lines.append("Upcoming events:")
            for e in upcoming {
                var s = "• [\(e.priority.rawValue)] \(e.name) — \(e.eventType.discipline.label)/\(e.eventType.label) on \(iso(e.date))"
                if let t = e.targetCTL { s += " (target CTL \(Int(t)))" }
                let tss = TrainingDataStore.shared.raceLoad(e)
                    .reduce(0) { $0 + $1.tss }
                if tss > 0 { s += ", expected ~\(Int(tss.rounded())) TSS (\(e.effort.label.lowercased()))" }
                lines.append("  " + s)
            }
        }
        let warn = plan.rampWarnings(asOf: today).count
        for missed in plan.missedTargets {
            lines.append("⚠️ \(missed.event.name): the target CTL \(Int(missed.event.targetCTL ?? 0)) is out of reach within the max ramp rate; the plan gets to \(Int(missed.ctl.rounded())).")
        }
        if warn > 0 { lines.append("⚠️ \(warn) week(s) ramp faster than the max ramp rate (\(Int(params.maxRampRate)) CTL/wk).") }
        return lines.joined(separator: "\n")
    }

    /// True while the ATP's current week is a planned low-volume week (recovery,
    /// or peak/race/transition) — the training-load prompt section uses this to
    /// frame low week-to-date numbers as intentional.
    static func reducedVolumePlanned() -> Bool {
        guard let plan = ATPEngine.current() else { return false }
        let today = Calendar.current.startOfDay(for: Date())
        guard let cur = plan.weeks.first(where: { today >= $0.weekStart && today <= weekEnd($0.weekStart) }) else { return false }
        return cur.isRecovery || cur.isTaper || !cur.period.isBaseOrBuild
    }

    private static func weekEnd(_ weekStart: Date) -> Date {
        Calendar.current.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
    }
    private static func iso(_ date: Date) -> String { DateFormatter.ymd.string(from: date) }
    private static func parseDay(_ s: String?) -> Date? {
        guard let s, let d = DateFormatter.ymd.date(from: s) else { return nil }
        return Calendar.current.startOfDay(for: d)
    }
}
