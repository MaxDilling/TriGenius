import Foundation

// MARK: - Week planner: sessions for the free days of the next 7 days
//
// Three steps. `WeekLayout` decides which days are free, in which sport and with how much
// load; one AI call writes a session for each and says why; `PlanCheck` has the last word,
// and what it objects to goes back to the AI exactly once. What still fails is left out.
//
// By default nothing happens until the athlete taps, and nothing is written until they
// accept (`WeekPlanSheet`). With `AppSettings.fillsFreeDays` on, the first launch of a day
// fills them. Either way only a free day is written to: no existing session is touched.
//
// Without a reachable AI the days stay empty.

@MainActor
@Observable
final class WeekPlanner {

    /// A checked session, ready to be written.
    struct Proposal: Identifiable {
        let date: Date
        let workoutData: [String: Any]
        let templateId: String?
        let reason: String
        let family: SportFamily
        let tss: Double
        let isHard: Bool
        let deload: Deload.State
        var id: Date { date }

        var name: String { workoutData["name"] as? String ?? family.displayName }
    }

    enum Failure: LocalizedError {
        case notSetUp
        case unreachable(String)
        case unusable

        var errorDescription: String? {
            switch self {
            case .notSetUp: "Your coach has no AI model to plan with yet. Set it up in Settings, AI Model."
            case .unreachable(let reason): "Your coach couldn't be reached: \(reason)"
            case .unusable: "The coach's suggestions didn't fit your week, so none are shown."
            }
        }
    }

    static let shared = WeekPlanner()

    /// The automatic planning is under way.
    private(set) var isFilling = false
    /// Why it left today's free days empty; nil when it didn't.
    private(set) var automaticFailure: String?

    // MARK: The free days

    /// The coming 7 days from the store. `skippingFilled` leaves out the days the app has
    /// filled once: a session the athlete deleted or moved does not come back.
    static func layout(weeklyStructure: WeeklyStructure, atpPlan: ATPPlan?, tissue: TissueCardModel.Input?, form: Double?,
                       skippingFilled: Bool = false, store: TrainingDataStore = .shared, now: Date = .now) -> WeekLayout {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int, from date: Date) -> Date { calendar.date(byAdding: .day, value: offset, to: date) ?? date }
        let thisWeek = TrainingVolume.weekStart(of: today)
        let weeks = [thisWeek, day(7, from: thisWeek)]
        var input = WeekLayout.Input(today: today)

        let recent = store.activities(since: day(-28, from: today))
        for record in recent where record.date >= day(-1, from: thisWeek) {
            let steps = record.isPlanned ? WorkoutPayloadBuilder.parseSteps(record.stepsJSON) ?? [] : []
            input.fixed += record.sportContributions.map { part in
                // Without a plan the average has to tell: at that intensity throughout.
                let average = PlannedTSS.load(intensity: PlannedTSS.hardIF, seconds: part.durationMinutes * 60)
                let isHard = part.family != .strength && part.durationMinutes > 0 && part.tss >= average
                return .init(date: calendar.startOfDay(for: record.date), family: part.family,
                             tss: record.family == .strength ? record.trainingLoad.total : part.tss,
                             isHard: isHard || Self.isHard(steps: steps, family: part.family, tss: part.tss, store: store))
            }
            if calendar.isDate(record.date, inSameDayAs: today) { input.closed[today] = .done }
        }
        for plan in store.asExpected(store.openScheduledWorkouts(from: today, to: day(13, from: thisWeek))) where !plan.isAdaptiveSuggestion {
            let date = calendar.startOfDay(for: plan.date)
            if let legs = plan.raceLoad {
                input.fixed += legs.map { .init(date: date, family: $0.sport, tss: $0.tss, isHard: true) }
                continue
            }
            let steps = WorkoutPayloadBuilder.parseSteps(plan.stepsJSON) ?? []
            let tss = plan.resolvedTargetTSS
            input.fixed.append(.init(date: date, family: plan.family, tss: plan.family == .strength ? plan.plannedLoad.total : tss,
                                     isHard: isHard(steps: steps, family: plan.family, tss: tss, store: store)))
        }

        for week in weeks {
            input.targets[week] = WeeklyTargets.targets(scheduled: [], weeklyStructure: weeklyStructure, atpPlan: atpPlan, referenceDate: week)
                .mapValues(\.tss)
            if let plan = atpPlan?.weeks.first(where: { $0.weekStart == week }) {
                if plan.isRecovery { input.recovery.insert(week) }
                if plan.isTaper || !plan.period.isBaseOrBuild { input.eased.insert(week) }
            }
        }
        let parts = recent.flatMap { record in
            record.sportContributions.map { ($0.family, points: record.family == .strength ? record.trainingLoad.total : $0.tss) }
        }
        for (family, parts) in Dictionary(grouping: parts, by: \.0) {
            input.habits[family] = .init(sessionsPerWeek: Double(parts.count) / 4, largestTSS: parts.map(\.points).max() ?? 0)
        }
        input.trainsStrength = weeklyStructure.trains(.strength)
        input.countsStrength = weeklyStructure.countsStrength
        input.restWeekday = WeekLayout.weekday(stored: weeklyStructure.preferredRestDay)
        input.longWeekdays[.run] = WeekLayout.weekday(stored: weeklyStructure.longRunDay)
        input.longWeekdays[.bike] = WeekLayout.weekday(stored: weeklyStructure.longRideDay)

        let horizon = (0..<WeekLayout.horizonDays).map { day($0, from: today) }
        for availability in CalendarService.shared.availability(from: today, to: horizon.last ?? today) where availability.allDay {
            input.closed[availability.date] = .calendar
        }
        // The evening is no time to plan the day.
        if calendar.component(.hour, from: now) >= 18, input.closed[today] == nil { input.closed[today] = .over }
        if skippingFilled {
            let filled = filledDays
            for date in horizon where input.closed[date] == nil && (filled.contains(DateFormatter.ymd.string(from: date))
                || store.scheduledWorkout(id: WeekLayout.planId(day: date)) != nil) {
                input.closed[date] = .filledBefore
            }
        }

        for forecast in tissue?.forecasts ?? [] {
            for state in forecast.ahead where !state.governingLevel.isClear {
                for family in SportFamily.triathlon where loads(family, forecast.group) {
                    input.loaded[calendar.startOfDay(for: state.date), default: []].insert(family)
                }
            }
        }
        input.isDeeplyFatigued = form.map { $0 <= ProactiveCoach.tsbOvertrainedThreshold } ?? false
        return WeekLayout(input)
    }

    /// Today's open session that is a hard one.
    static func hardSessionToday(store: TrainingDataStore = .shared, now: Date = .now) -> WorkoutRecord? {
        hardSessions(from: now, to: now, store: store).first
    }

    /// The open sessions of these days that are hard ones and the athlete's to change: no
    /// race, no suggestion of the watch.
    static func hardSessions(from: Date, to: Date, store: TrainingDataStore) -> [WorkoutRecord] {
        store.openScheduledWorkouts(from: from, to: to).filter {
            !$0.isReadOnly && isHard(steps: WorkoutPayloadBuilder.parseSteps($0.stepsJSON) ?? [], family: $0.family, tss: $0.resolvedTargetTSS, store: store)
        }
    }

    private static func isHard(steps: [[String: Any]], family: SportFamily, tss: Double, store: TrainingDataStore) -> Bool {
        family != .strength && WeekLayout.isHard(tss: tss, hardSeconds: PlannedTSS.hardSeconds(
            compactSteps: steps, family: family, thresholds: store.latestSnapshot()))
    }

    /// Whether `group` is one of the tissues hard work in `family` rests on.
    private static func loads(_ family: SportFamily, _ group: TissueGroup) -> Bool {
        TissueSession.groups(TissueConstants.enduranceWeights[family] ?? [:], share: TissueConstants.mainShare).contains(group)
    }

    // MARK: Proposing

    /// Sessions for `layout`'s slots, checked. Throws a `Failure`, or `CancellationError`.
    func propose(for layout: WeekLayout, settings: AppSettings) async throws -> [Proposal] {
        guard settings.canCoachAnswer else { throw Failure.notSetUp }
        let backend = settings.makePlanBackend() ?? settings.makeBackend()
        return try await propose(for: layout, memory: CoachMemory()) { message in
            backend.resetConversation()
            return try await backend.respond(userMessage: message, systemPrompt: Self.systemPrompt, tools: [])
        }
    }

    /// `ask` sends one message to the model and returns its reply.
    func propose(for layout: WeekLayout, memory: CoachMemory, ask: (String) async throws -> String) async throws -> [Proposal] {
        let sports = Set(SportFamily.selectable.filter(memory.weeklyStructure.trains))
        let message = Self.message(for: layout, memory: memory)
        func reply(to message: String) async throws -> String {
            do {
                return try await ask(message)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw Failure.unreachable(error.localizedDescription)
            }
        }

        let first = try await reply(to: message)
        var (proposals, problems) = Self.read(first, for: layout, sports: sports)
        if !problems.isEmpty {
            let second = try await reply(to: message + """


                === YOUR FIRST ANSWER DID NOT PASS THE APP'S CHECK ===
                \(first)

                Problems:
                \(problems.map { "- \($0)" }.joined(separator: "\n"))

                Correct these problems, keep everything else, and send the complete JSON again.
                """)
            (proposals, _) = Self.read(second, for: layout, sports: sports)
        }
        let passing = PlanCheck.passing(proposals.map(\.checked), for: layout, sports: sports)
        proposals.removeAll { !passing.contains($0.date) }
        guard !proposals.isEmpty else { throw Failure.unusable }
        return proposals
    }

    /// The sessions of a reply with what is wrong about them.
    static func read(_ reply: String, for layout: WeekLayout, sports: Set<SportFamily>,
                     store: TrainingDataStore = .shared) -> (proposals: [Proposal], problems: [String]) {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let object = String(reply[start...end]).jsonObject, let items = object["sessions"] as? [[String: Any]] else {
            return ([], ["The answer was not one JSON object with a \"sessions\" list."])
        }
        let thresholds = store.latestSnapshot()
        var proposals: [Proposal] = []
        var problems: [String] = []
        for item in items {
            let label = item["date"] as? String ?? "A session"
            guard let date = DateFormatter.ymd.date(from: label) else {
                problems.append("\(label): `date` must be YYYY-MM-DD.")
                continue
            }
            var raw = item["workout_data"] as? [String: Any] ?? [:]
            var template: WorkoutTemplate?
            if let id = Coerce.string(item["template_id"]), !id.isEmpty {
                template = store.template(id: id)
                guard let template, template.recurrence == nil else {
                    problems.append("\(label): template_id \(id) is not in TEMPLATES.")
                    continue
                }
                raw = template.workoutData
            }
            let reason = (item["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if template == nil, (raw["description"] as? String ?? "").isEmpty, !reason.isEmpty { raw["description"] = reason }
            let (data, _, errors) = WorkoutNormalizer.normalize(raw, thresholds: thresholds)
            guard errors.isEmpty else {
                problems += errors.map { "\(label): \($0)" }
                continue
            }
            let family = SportFamily(sportKey: Coerce.token(data["sport"] as? String, default: "other"))
            let steps = data["steps"] as? [[String: Any]] ?? []
            let tss = family == .strength ? StrengthPoints.load(tss: 0, strengthSets: StrengthSets.plannedSets(steps)).total
                : PlannedTSS.estimate(compactSteps: steps, family: family, thresholds: thresholds) ?? 0
            proposals.append(Proposal(
                date: date, workoutData: data, templateId: template?.id, reason: reason, family: family, tss: tss,
                isHard: isHard(steps: steps, family: family, tss: tss, store: store),
                deload: WeekLayout.deload(family, inRecovery: layout.input.recovery.contains(TrainingVolume.weekStart(of: date)),
                                          countsStrength: layout.input.countsStrength)))
        }
        problems += PlanCheck.problems(proposals.map(\.checked), for: layout, sports: sports).map(\.text)
        return (proposals.sorted { $0.date < $1.date }, problems)
    }

    // MARK: Writing

    /// Write the accepted sessions, each only while its day is still free.
    func accept(_ proposals: [Proposal]) async {
        for proposal in proposals where Self.isFree(proposal.date) { await write(proposal) }
    }

    private static func isFree(_ date: Date, store: TrainingDataStore = .shared) -> Bool {
        store.openScheduledWorkouts(from: date, to: date).allSatisfy(\.isAdaptiveSuggestion) && store.activities(from: date, to: date).isEmpty
    }

    private func write(_ proposal: Proposal, id: String = "local:\(UUID().uuidString)") async {
        _ = await DataSyncCoordinator.shared.addPlan(workoutData: proposal.workoutData, date: proposal.date,
                                                     templateId: proposal.templateId, deload: proposal.deload, id: id)
    }

    // MARK: Filling free days without asking

    private static let filledDaysKey = "week_planner_filled_days"
    private static let lastRunKey = "week_planner_last_run"
    private static let cloud = NSUbiquitousKeyValueStore.default

    /// The days the app has filled, on any of the athlete's devices.
    private static var filledDays: Set<String> {
        Set((UserDefaults.standard.stringArray(forKey: filledDaysKey) ?? []) + (cloud.array(forKey: filledDaysKey) as? [String] ?? []))
    }

    private static func remember(filled days: [Date]) {
        let today = DateFormatter.ymd.string(from: .now)
        let all = filledDays.union(days.map { DateFormatter.ymd.string(from: $0) }).filter { $0 >= today }.sorted()
        UserDefaults.standard.set(all, forKey: filledDaysKey)
        cloud.set(all, forKey: filledDaysKey)
    }

    private static func ranToday(_ today: String) -> Bool {
        UserDefaults.standard.string(forKey: lastRunKey) == today || cloud.string(forKey: lastRunKey) == today
    }

    static func deleteAll() {
        for key in [filledDaysKey, lastRunKey] {
            UserDefaults.standard.removeObject(forKey: key)
            cloud.removeObject(forKey: key)
        }
    }

    /// The automatic planning, after a launch's sync: at most one AI request (and its one
    /// retry) a day over all devices, and only when there is something to fill.
    func fillFreeDays(settings: AppSettings) async {
        let today = DateFormatter.ymd.string(from: .now)
        guard settings.fillsFreeDays else {
            automaticFailure = nil
            return
        }
        guard !Self.ranToday(today) else { return }
        automaticFailure = nil
        let pmc = PMCEngine.current()
        let atpPlan = ATPEngine.current(pmc: pmc)
        let layout = Self.layout(weeklyStructure: CoachMemory().weeklyStructure, atpPlan: atpPlan,
                                 tissue: TissueCardModel.Input.live(atpPlan: atpPlan)?.input, form: pmc.snapshot?.tsb, skippingFilled: true)
        guard !layout.slots.isEmpty else { return }
        guard settings.canCoachAnswer else {
            automaticFailure = Failure.notSetUp.errorDescription
            return
        }
        UserDefaults.standard.set(today, forKey: Self.lastRunKey)
        Self.cloud.set(today, forKey: Self.lastRunKey)
        isFilling = true
        defer { isFilling = false }
        do {
            let proposals = try await propose(for: layout, settings: settings)
            // The setting may have been switched off, or a day taken, while the AI answered.
            guard settings.fillsFreeDays else { return }
            for proposal in proposals where Self.isFree(proposal.date) {
                let id = WeekLayout.planId(day: proposal.date)
                guard TrainingDataStore.shared.scheduledWorkout(id: id) == nil else { continue }
                await write(proposal, id: id)
                Self.remember(filled: [proposal.date])
            }
        } catch {
            automaticFailure = error.localizedDescription
        }
    }
}

extension WeekPlanner.Proposal {
    var checked: PlanCheck.Session {
        PlanCheck.Session(date: date, family: family, tss: tss, isHard: isHard,
                          refusedExercises: templateId == nil ? refusedExercises : [])
    }

    /// Exercises the athlete's strength profile keeps out. A template is the athlete's own choice.
    private var refusedExercises: [String] {
        guard family == .strength else { return [] }
        let profile = StrengthProfile.stored
        return StrengthSets.plannedSets(workoutData["steps"] as? [[String: Any]] ?? []).compactMap(\.exerciseId)
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .filter { ExerciseLibrary.find(id: $0).map(profile.allows) != true }
    }
}

// MARK: - Prompt

extension WeekPlanner {

    static let systemPrompt = """
    You write training sessions for one athlete. The app has already decided which days are free, which sport and kind each day gets and how much load it needs: TSS, or hard sets for strength. You decide what each session looks like and say why.

    Answer with ONE JSON object and nothing else, no text before or after it:
    {"sessions": [
      {"date": "2026-01-12", "reason": "Easy volume after Sunday's long ride.", "workout_data": {"name": "Easy Run", "sport": "running", "duration_minutes": 40}},
      {"date": "2026-01-13", "reason": "One repeat more than last week.", "workout_data": {"name": "Threshold 4×8 min", "sport": "cycling", "steps": [
        {"type": "warmup", "duration_seconds": 900},
        {"type": "repeat", "repeat_count": 4, "repeat_steps": [
          {"type": "interval", "duration_seconds": 480, "target_type": "power", "target_percent": 97},
          {"type": "recovery", "duration_seconds": 180}]},
        {"type": "cooldown", "duration_seconds": 600}]}},
      {"date": "2026-01-14", "reason": "Your usual gym session fits here.", "template_id": "ID from TEMPLATES"}
    ]}

    RULES
    1. Write one session for every line in SESSIONS TO WRITE, on its date, in its sport, of its kind, with its TSS or hard sets. Never use another date.
    2. You may swap two lines between their two days when the athlete's context gives a reason, e.g. a preference for a day. Swap sport, kind and load together.
    3. HARD LIMITS are binding. If a line would break one, write an easy session in another of the athlete's sports with the same TSS, or leave that day out.
    4. kind easy or long: give only `duration_minutes`, the minutes of the line. No `steps`, no targets.
    5. kind quality: give `steps`: warmup, one repeat block, cooldown. All steps together take about the minutes of the line. Set targets only as `target_percent` of the athlete's threshold: cycling `power`, running `pace`, swimming `pace` (a higher percent is faster). Work at 91 to 105 percent.
    6. kind strength: 2 to 5 exercises, only ids from EXERCISES. Each step: {"type": "exercise", "exercise_id": "...", "load": "auto", "sets": [{"reps": 8, "rest_seconds": 90}]}, one entry per set. When the line names hard sets, the sets of all exercises together come to that number; warm-up sets and stretches do not count. Write no weights: the app sets them.
    7. Build on LAST SESSIONS: change one thing, never two. Never build on a session marked `\(TrainingContext.lighterMark)`: build on the last one without that mark.
    8. When a template fits the line's sport, kind and load, use its `template_id` instead of `workout_data`.
    9. A line marked `recovery week` already has the lower load. Do not shorten it further.
    10. `reason`: one short sentence to the athlete, at most 12 words, about why this session on this day. No numbers from the lines, and nothing about muscles or tendons: the app computes what a session loads.
    """

    /// Everything the model needs for `layout`, once.
    static func message(for layout: WeekLayout, memory: CoachMemory, store: TrainingDataStore = .shared, now: Date = .now) -> String {
        func day(_ date: Date) -> String {
            "\(DateFormatter.ymd.string(from: date)) \(date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US")).weekday(.abbreviated)))"
        }
        let families = SportFamily.selectable.filter { family in layout.slots.contains { $0.family == family } }
        let busy = Dictionary(uniqueKeysWithValues: CalendarService.shared
            .availability(from: layout.input.today, to: layout.days.last?.date ?? layout.input.today).map { ($0.date, $0.busyMinutes) })
        let slots = layout.slots.map { slot in
            var parts = [day(slot.date), slot.family.coachName, slot.kind.rawValue]
            if let sets = slot.sets { parts.append("\(sets) hard sets") } else if slot.kind != .strength { parts.append("\(Int(slot.tss)) TSS") }
            parts.append("about \(slot.minutes) min")
            if layout.input.recovery.contains(TrainingVolume.weekStart(of: slot.date)) { parts.append("recovery week") }
            if let minutes = busy[slot.date], minutes >= 60 { parts.append("calendar: \(minutes / 60) h of appointments") }
            return "- " + parts.joined(separator: " · ")
        }
        let templates = store.templates().filter { families.contains($0.family) && $0.recurrence == nil }.map { template in
            let steps = template.workoutData["steps"] as? [[String: Any]] ?? []
            let thresholds = store.latestSnapshot()
            var parts = [template.name, template.family.coachName]
            if template.family == .strength {
                parts.append("\(StrengthPoints.hardSets(StrengthSets.plannedSets(steps)).count) hard sets")
            } else if let tss = PlannedTSS.estimate(compactSteps: steps, family: template.family, thresholds: thresholds) {
                parts.append("\(Int(tss)) TSS")
                if isHard(steps: steps, family: template.family, tss: tss, store: store) { parts.append("hard") }
            }
            return "\(template.id) — " + parts.joined(separator: " · ")
        }
        let planned = TrainingContext.plannedLines(store: store, now: now)
        let recent = families.map { family in
            let lines = TrainingContext.recentLines(family: family, store: store, now: now)
            return "\(family.coachName):\n" + (lines.isEmpty ? "none" : lines.joined(separator: "\n"))
        }

        var parts = [
            memory.contextSummary(history: store.performanceHistory()),
            "=== LAST SESSIONS, newest first ===\n" + recent.joined(separator: "\n"),
            "=== ALREADY PLANNED, never change or repeat these ===\n" + (planned.isEmpty ? "nothing" : planned.joined(separator: "\n")),
        ]
        if !templates.isEmpty { parts.append("=== TEMPLATES: template_id — name ===\n" + templates.joined(separator: "\n")) }
        if families.contains(.strength) {
            parts.append("=== EXERCISES ===\n" + WorkoutSchedulingToolHandler.exerciseCatalog(group: nil, equipment: nil, profile: .stored))
        }
        let language = Locale(identifier: "en").localizedString(forLanguageCode: Locale.preferredLanguages.first ?? "en") ?? "English"
        parts.append("Today is \(day(now)). Write `name` and `reason` in \(language).")
        parts.append("=== SESSIONS TO WRITE: date · sport · kind · load · duration ===\n" + slots.joined(separator: "\n"))
        return parts.joined(separator: "\n\n")
    }
}
