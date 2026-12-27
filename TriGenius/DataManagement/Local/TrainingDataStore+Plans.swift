import Foundation
import SwiftData

extension TrainingDataStore {
    // MARK: - Scheduled (planned) workouts

    /// Upsert a batch of planned workouts (insert new, update existing by id).
    /// Dates are normalized to start-of-day. Updating an existing row leaves any
    /// already-recorded completed section intact (only the plan fields change) —
    /// including `date`, which on a folded row is the actual day, not the planned
    /// one still on the provider's calendar.
    func ingestScheduled(_ workouts: [IngestedScheduledWorkout]) {
        guard !workouts.isEmpty else { return }
        let cal = Calendar.current
        for w in workouts {
            let id = w.id
            let day = cal.startOfDay(for: w.date)
            if let record = (try? context.fetch(
                FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })))?.first {
                record.set(\.source, w.source)
                record.set(\.plannedDate, day)
                if !record.isCompleted { record.set(\.date, day) }
                record.set(\.sport, w.sport)
                record.set(\.name, w.name)
                record.set(\.isPlanned, true)
                record.set(\.targetDurationMinutes, w.targetDurationMinutes)
                record.set(\.targetDistanceMeters, w.targetDistanceMeters)
                record.set(\.targetTSS, w.targetTSS)
                record.set(\.notes, w.notes)
                record.set(\.stepsJSON, w.stepsJSON)
                record.set(\.poolLengthMeters, w.poolLengthMeters)
                record.set(\.isAdaptiveSuggestion, w.isAdaptiveSuggestion)
                var refs = w.externalRefsJSON.jsonObject as? [String: String] ?? [:]
                if let aid = w.associatedActivityId { refs[Self.completedRefKey] = "\(w.source):\(aid)" }
                if record.externalRefs != refs { record.externalRefsJSON = String(compactJSON: refs) }
                if let aid = w.associatedActivityId {
                    foldStandaloneCompleted(into: record, source: w.source, rawActivityId: aid)
                }
            } else {
                let rec = WorkoutRecord(
                    id: w.id, source: w.source, date: day, sport: w.sport, name: w.name,
                    externalRefsJSON: w.externalRefsJSON,
                    isPlanned: true,
                    targetDurationMinutes: w.targetDurationMinutes, targetDistanceMeters: w.targetDistanceMeters,
                    targetTSS: w.targetTSS,
                    stepsJSON: w.stepsJSON, notes: w.notes, poolLengthMeters: w.poolLengthMeters
                )
                rec.plannedDate = day
                rec.isAdaptiveSuggestion = w.isAdaptiveSuggestion
                rec.deload = w.deload
                context.insert(rec)
                if let aid = w.associatedActivityId {
                    rec.setExternalRef(target: Self.completedRefKey, externalId: "\(w.source):\(aid)")
                    foldStandaloneCompleted(into: rec, source: w.source, rawActivityId: aid)
                }
            }
        }
        guard context.hasChanges else { return }
        dedupeWorkouts()
        try? context.save()
        markChanged()
    }

    /// When a plan names its completed activity (`associatedActivityId`) but that
    /// activity was already ingested as a standalone completed row (the launch sync
    /// pulls activities before the calendar), fold the actuals into the plan row and
    /// drop the standalone — so a finished plan never shows as both "open plan" and
    /// "completed activity". No-op if the plan is already completed or no standalone
    /// row exists.
    private func foldStandaloneCompleted(into plan: WorkoutRecord, source: String, rawActivityId: String) {
        guard !plan.isCompleted else { return }
        let standaloneId = "\(source):\(rawActivityId)"
        guard let activity = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.id == standaloneId && $0.isCompleted && !$0.isPlanned }
        )))?.first else { return }
        fold(activity: activity, into: plan)
    }

    /// Fold a standalone completed `activity` into an open `plan`: move its actuals
    /// (and athlete edits) onto the plan row, link it (`completedRef`) and drop the
    /// standalone — the single place a separate completed row collapses into its
    /// plan, shared by the calendar-driven `foldStandaloneCompleted` and the manual
    /// `linkActual`. The plan row moves to the activity's actual date/start time;
    /// its planned slot stays in `plannedDate`/`plannedStartMinute`.
    private func fold(activity: WorkoutRecord, into plan: WorkoutRecord) {
        plan.overridesJSON = activity.overridesJSON
        Self.applyCompleted(CompletedSection(activity), to: plan)
        plan.setExternalRef(target: Self.completedRefKey, externalId: activity.id)
        context.delete(activity)
    }

    // MARK: - Manual pairing override
    //
    // The automatic ingest fold pairs a completed activity to a plan only by the
    // provider's explicit completion link. Where no link exists (Apple Watch plans
    // have no HealthKit→plan link) or it names the wrong session, these two let
    // the athlete pair by hand: split a wrong pairing, then attach the right
    // activity.

    /// Split a folded plan row (`isPlanned && isCompleted`) back into an open plan
    /// and a standalone completed activity. The actual is re-materialized as its own
    /// row keyed by the completion id (`externalRefs["completed"]`), so it is
    /// preserved and re-upserts in place on the next provider sync; the plan
    /// returns to open. No-op unless the row is a folded plan carrying a completion link.
    func unlinkActual(planId: String) {
        guard let plan = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.id == planId && $0.isPlanned && $0.isCompleted }
        )))?.first else { return }
        unfold(plan)
        try? context.save()
        markChanged()
    }

    /// Split a folded plan back into an open plan + a standalone completed row.
    /// The plan returns to its planned slot (`plannedDate`/`plannedStartMinute`);
    /// the standalone keeps the actual date/time and the athlete's edits. Does not
    /// save; no-op without a completion link.
    func unfold(_ plan: WorkoutRecord) {
        guard let activityId = plan.externalRefs[Self.completedRefKey] else { return }
        let activity = WorkoutRecord(id: activityId, source: "", date: plan.date, sport: "", name: "")
        Self.applyCompleted(CompletedSection(plan), to: activity)
        activity.source = activityId.components(separatedBy: ":").first ?? plan.source
        activity.name = SportFamily(sportKey: plan.sport).displayName
        activity.overridesJSON = plan.overridesJSON
        context.insert(activity)
        Self.clearCompleted(plan)
        plan.setExternalRef(target: Self.completedRefKey, externalId: nil)
    }

    /// Strip a folded plan back to an open one on its planned slot.
    static func clearCompleted(_ plan: WorkoutRecord) {
        plan.isCompleted = false
        plan.date = plan.plannedDate ?? plan.date
        plan.startMinute = plan.plannedStartMinute
        plan.durationMinutes = 0
        plan.distanceKm = 0
        plan.tss = nil
        plan.tssBasis = nil
        plan.detailsJSON = ""
        plan.powerCurveJSON = ""
        plan.paceCurveJSON = ""
        plan.streamsData = Data()
        plan.zoneHistogramData = Data()
        plan.segmentsJSON = ""
        plan.steadyHR20 = 0
        plan.peakHR = 0
        plan.paceHRProfileJSON = ""
        plan.submaxProfileJSON = ""
        plan.wPrimeFloorsJSON = ""
        plan.ingestVersion = 0
        plan.overridesJSON = "{}"
    }

    /// Apply the provider's authoritative plan→activity completion links to plans
    /// pushed to `target` (`links`: provider workout id → raw activity id). Garmin's
    /// calendar names the activity that completed each workout; a contradicting
    /// pairing (a manual link to another session, or a link the provider changed)
    /// is undone first (the stray actual re-materializes as a standalone row and
    /// re-pairs on the next ingest) before the named activity is linked and folded in.
    func applyProviderCompletions(target: String, links: [String: String]) {
        guard !links.isEmpty else { return }
        let plans = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned }
        ))) ?? []
        var changed = false
        for plan in plans {
            guard let workoutId = plan.externalRefs[target],
                  let rawActivityId = links[workoutId] else { continue }
            let activityId = "\(target):\(rawActivityId)"
            guard plan.externalRefs[Self.completedRefKey] != activityId else { continue }
            if plan.isCompleted { unfold(plan) }
            plan.setExternalRef(target: Self.completedRefKey, externalId: activityId)
            foldStandaloneCompleted(into: plan, source: target, rawActivityId: rawActivityId)
            changed = true
        }
        guard changed else { return }
        dedupeWorkouts()
        try? context.save()
        markChanged()
    }

    /// Fold a standalone completed activity into an open plan by hand — the
    /// athlete-driven counterpart to the automatic ingest fold. No-op unless the
    /// activity is a standalone completed row and the target an open plan.
    func linkActual(activityId: String, toPlanId planId: String) {
        guard let activity = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
                  predicate: #Predicate { $0.id == activityId && $0.isCompleted && !$0.isPlanned }
              )))?.first,
              let plan = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
                  predicate: #Predicate { $0.id == planId && $0.isPlanned && !$0.isCompleted }
              )))?.first else { return }
        fold(activity: activity, into: plan)
        try? context.save()
        markChanged()
    }

    /// All open plans (`isPlanned && !isCompleted`), nearest planned day to
    /// `activity` first — the candidates the detail view offers for a manual link.
    /// Deliberately unfiltered: pairing is the athlete's explicit choice, never a
    /// date/sport match.
    func openPlansMatching(activity: WorkoutRecord) -> [WorkoutRecord] {
        let plans = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && !$0.isCompleted }
        ))) ?? []
        return plans.sorted {
            abs($0.date.timeIntervalSince(activity.date)) < abs($1.date.timeIntervalSince(activity.date))
        }
    }

    /// Planned workouts in `[from, to]` that are still outstanding (not yet
    /// completed). Centralizes the plan/activity de-duplication so the Agenda,
    /// calendar and projections hide a plan the moment its completion lands.
    func openScheduledWorkouts(from: Date, to: Date) -> [WorkoutRecord] {
        let cal = Calendar.current
        let lo = cal.startOfDay(for: from)
        let hi = cal.startOfDay(for: to)
        let descriptor = FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && !$0.isCompleted && $0.date >= lo && $0.date <= hi },
            sortBy: [SortDescriptor(\.date, order: .forward)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// All planned workouts within `[from, to]` (start-of-day inclusive), ascending —
    /// including ones already completed (a done plan still carries its targets).
    func scheduledWorkouts(from: Date, to: Date) -> [WorkoutRecord] {
        let cal = Calendar.current
        let lo = cal.startOfDay(for: from)
        let hi = cal.startOfDay(for: to)
        let descriptor = FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && $0.date >= lo && $0.date <= hi },
            sortBy: [SortDescriptor(\.date, order: .forward)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// The weeks on plan (`PlanStreak`). A deleted or moved plan leaves no trace, so it
    /// counts where it stands now. Reads half a year, and everything only for a streak
    /// that reaches further back.
    func planStreak(atpPlan: ATPPlan?, isSynced: Bool, today: Date = .now) -> PlanStreak {
        let perf = Perf.begin("PlanStreak"); defer { Perf.end(perf) }
        let recent = planStreak(since: TrainingVolume.recentWeekStarts(weeks: 26, today: today).first ?? .distantPast,
                                atpPlan: atpPlan, isSynced: isSynced, today: today)
        return recent.weeks.contains { $0.state == .missed } ? recent
            : planStreak(since: .distantPast, atpPlan: atpPlan, isSynced: isSynced, today: today)
    }

    /// The weeks on plan from `since`'s on, judged from the first workout on.
    func planStreak(since: Date, atpPlan: ATPPlan?, isSynced: Bool, today: Date = .now) -> PlanStreak {
        let cal = Calendar.current
        func week(_ date: Date) -> Date { TrainingVolume.weekStart(of: date) }
        let running = week(today)
        let end = cal.date(byAdding: .day, value: 6, to: running) ?? running
        guard let first = firstWorkoutDate else {
            return PlanStreak(goals: [:], done: [:], breaks: planBreaks, ahead: 0, isSynced: isSynced, today: today)
        }
        let start = week(max(since, first))

        // A finished week counts with the goal it had; the ones not kept yet as they stand.
        let kept = finishedWeeks().filter { $0.weekStart >= start && $0.weekStart < running }
        let keptWeeks = Set(kept.map(\.weekStart))
        var open: [Date] = []
        var monday = start
        while monday <= running {
            if !keptWeeks.contains(monday) { open.append(monday) }
            monday = week(cal.date(byAdding: .weekOfYear, value: 1, to: monday) ?? .distantFuture)
        }
        let planned = scheduledForGoals(from: start, to: end)
        let goals = weekGoals(open, scheduled: planned, atpPlan: atpPlan)
            .merging(kept.map { ($0.weekStart, $0.goal) }) { _, kept in kept }
        let load = dailyLoad(from: start, to: today)
        let done = Dictionary(load.map { (week($0.date), $0.load.total) }, uniquingKeysWith: +)
        let ahead = planned.filter { !$0.isCompleted && $0.date >= cal.startOfDay(for: today) }
            .reduce(0) { $0 + $1.plannedLoad.total }
        let hasStrength = coachWeeklyStructure().countsStrength || load.contains { $0.load.strength > 0 }
            || planned.contains { $0.family == .strength }
        return PlanStreak(goals: goals, done: done, breaks: planBreaks, ahead: ahead, isSynced: isSynced,
                          hasStrength: hasStrength, today: today)
    }

    /// The plans a week's goal reads.
    func scheduledForGoals(from: Date, to: Date) -> [WorkoutRecord] {
        asExpected(scheduledWorkouts(from: from, to: to).filter { !$0.isAdaptiveSuggestion })
    }

    /// The goal of each of `weeks` as the plans and settings stand now; none without one.
    func weekGoals(_ weeks: [Date], scheduled: [WorkoutRecord], atpPlan: ATPPlan?) -> [Date: Double] {
        let byWeek = Dictionary(grouping: scheduled) { TrainingVolume.weekStart(of: $0.date) }
        let weeklyStructure = coachWeeklyStructure()
        return Dictionary(uniqueKeysWithValues: weeks.compactMap { week in
            WeeklyTargets.goal(scheduled: byWeek[week] ?? [], weeklyStructure: weeklyStructure, atpPlan: atpPlan, weekOf: week)
                .map { (week, $0) }
        })
    }

    /// What is still planned from `today` to the week's end, for `ThisWeek.message`. A
    /// suggestion of the watch is no commitment.
    func openSessions(today: Date = .now) -> [ThisWeek.Session] {
        let end = Calendar.current.date(byAdding: .day, value: 6, to: TrainingVolume.weekStart(of: today)) ?? today
        return openScheduledWorkouts(from: today, to: end).filter { !$0.isAdaptiveSuggestion }
            .map { ThisWeek.Session(date: $0.date, name: $0.source == Self.raceSource ? "Race" : $0.sportNames) }
    }

    /// The sessions of the week of `date` as they went, by day.
    func weekSessions(of date: Date, today: Date = .now) -> [ThisWeek.Entry] {
        let start = TrainingVolume.weekStart(of: date)
        let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
        let recovery = recoveryWeeks(), thresholds = latestSnapshot()
        let plans = openScheduledWorkouts(from: start, to: end).compactMap { plan in
            ThisWeek.state(ofOpen: plan.date, isSuggestion: plan.isAdaptiveSuggestion, isRace: plan.source == Self.raceSource, today: today)
                .map { ThisWeek.Entry(item: ActivityListItem(plan: plan, recovery: recovery, thresholds: thresholds), state: $0) }
        }
        let done = activityListItems(since: start).filter { TrainingVolume.weekStart(of: $0.start) == start }
        return (plans + done.map { .init(item: $0, state: .done) }).sorted { $0.item.start < $1.item.start }
    }

    /// The sessions that were planned and not done, by the Monday of their week.
    func missedSessions(today: Date = .now) -> [Date: [ThisWeek.Session]] {
        let missed = openScheduledWorkouts(from: .distantPast, to: today).filter {
            ThisWeek.state(ofOpen: $0.date, isSuggestion: $0.isAdaptiveSuggestion, isRace: $0.source == Self.raceSource, today: today) == .missed
        }
        return Dictionary(grouping: missed.map { ThisWeek.Session(date: $0.date, name: $0.sportNames) }) { TrainingVolume.weekStart(of: $0.date) }
    }

    /// The weeks pinned to 0 in the season plan.
    var pinnedBreaks: Set<Date> {
        Set(atpOverrides().filter { $0.pinnedTSS == 0 }.map { TrainingVolume.weekStart(of: $0.weekStart) })
    }

    /// The weeks that count as a break: a finished one as it was kept, the others by their pin.
    var planBreaks: Set<Date> {
        let kept = finishedWeeks()
        return pinnedBreaks.subtracting(kept.map(\.weekStart)).union(kept.filter(\.isBreak).map(\.weekStart))
    }

    /// Planned against done over the last half year (`PlanAdherence`); like in the streak, a
    /// deleted or moved plan counts where it stands now.
    func planAdherence(until: Date) -> PlanAdherence {
        let since = TrainingVolume.recentWeekStarts(weeks: 26, today: until).first ?? .distantPast
        let rows = (try? context.fetch(FetchDescriptor<WorkoutRecord>(predicate: #Predicate {
            $0.isPlanned && ($0.plannedDate ?? $0.date) >= since
        }))) ?? []
        let sessions = rows.compactMap { row -> PlanAdherence.Session? in
            func amounts(_ minutes: Double, _ load: TrainingLoad) -> PlanAdherence.Amounts {
                row.family == .strength ? .init(strengthMinutes: minutes, strengthPoints: load.strengthPoints)
                    : .init(minutes: minutes, tss: load.tss)
            }
            return .init(day: row.plannedDate ?? row.date, isDone: row.isCompleted,
                         isSuggestion: row.isAdaptiveSuggestion, isRace: row.source == Self.raceSource,
                         planned: amounts(row.plannedDurationMinutes, row.plannedLoad),
                         actual: amounts(row.durationMinutes, row.trainingLoad))
        }
        return PlanAdherence(sessions, breaks: planBreaks, until: until)
    }

    /// Fetch a single planned workout by id, or nil if it no longer exists. The id a
    /// provider's plan had also finds the plan it became (`takeOver`): an open page and the
    /// coach may still hold it.
    func scheduledWorkout(id: String) -> WorkoutRecord? {
        if let row = try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id && $0.isPlanned })
        ).first { return row }
        let provider = String(id.prefix { $0 != ":" }), raw = Self.rawId(id)
        guard WriteTarget.allCases.contains(where: { $0.refKey == provider }) else { return nil }
        return (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && $0.source == "local" && $0.externalRefsJSON.contains(raw) }
        )))?.first { $0.externalRefs[provider] == raw }
    }

    /// Fetch a single completed activity by id — the stored id or the raw
    /// provider id the coach sees (completed rows are keyed `source:rawId`).
    /// Falls back to folded plan rows, whose linked activity id lives in
    /// `externalRefs` (see `completedActivities`).
    func activity(id: String) -> WorkoutRecord? {
        let candidates = [id, "garmin:\(id)", "healthkit:\(id)", "local:\(id)"]
        if let hit = (try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { candidates.contains($0.id) && $0.isCompleted })
        ))?.first { return hit }
        // Narrowed in the store: every chat card of an open plan comes through here.
        return (try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isCompleted && $0.externalRefsJSON.contains(id) })
        ))?.first { rec in
            rec.externalRefs[Self.completedRefKey].map { candidates.contains($0) } == true
        }
    }

    /// Open future-dated, **TriGenius-authored** plans (`source == "local"`, from
    /// `from` onward) that have no external ref for `target` yet — the set
    /// `reconcileWriteTarget` re-pushes after a target switch. Provider-mirrored
    /// plans (e.g. `source == "garmin"`) are deliberately excluded: they already
    /// exist on their origin and are display-only, so re-pushing them would
    /// duplicate the workout on the provider.
    func plansMissingRef(target: String, from: Date) -> [WorkoutRecord] {
        let day = Calendar.current.startOfDay(for: from)
        let open = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && !$0.isCompleted && $0.source == "local" && $0.date >= day }
        ))) ?? []
        return open.filter { $0.externalRefs[target] == nil }
    }

    /// Open, locally-authored plans on or before `through` that are due for the app's
    /// changes: they still leave values to it, or are to be lightened.
    func duePlans(through: Date) -> [WorkoutRecord] {
        let day = Calendar.current.startOfDay(for: through)
        let recovery = recoveryWeeks()
        return ((try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && !$0.isCompleted && $0.source == "local" && $0.date <= day }
        ))) ?? []).filter { $0.hasAutomaticValues || $0.awaitsDeload(recovery) }
    }

    /// `plans` as they will be done (`WorkoutRecord.expected`), what every sum of planned
    /// load counts. For all rows at once: the season is laid out per call.
    func asExpected(_ plans: [WorkoutRecord]) -> [WorkoutRecord] {
        let recovery = recoveryWeeks()
        return plans.map { $0.expected(recovery, thresholds: latestSnapshot()) }
    }

    /// Open plans made from `templateId` after `after` — the ones its edits reach.
    func plans(templateId: String, after: Date) -> [WorkoutRecord] {
        let day = Calendar.current.startOfDay(for: after)
        return (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && !$0.isCompleted && $0.templateId == templateId && $0.date > day }
        ))) ?? []
    }

    func linkTemplate(planId: String, templateId: String) {
        guard let record = try? context.fetch(FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == planId })).first else { return }
        record.templateId = templateId
        try? context.save()
    }

    /// Every row that stands for a slot of `templateId`'s recurrence, done or not, by the slot's day.
    func seriesRows(templateId: String) -> [String: WorkoutRecord] {
        let prefix = Recurrence.planId(template: templateId, day: "")
        let rows = (try? context.fetch(FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id.starts(with: prefix) }))) ?? []
        return Dictionary(rows.map { (String($0.id.dropFirst(prefix.count)), $0) }) { first, _ in first }
    }

    /// The open workouts of `templateId`'s recurrence from `today` on, by the day they are
    /// on now: one moved here from a past slot is among them.
    func openSeries(templateId: String, from today: Date = Calendar.current.startOfDay(for: .now)) -> [WorkoutRecord] {
        seriesRows(templateId: templateId).values
            .filter { $0.isPlanned && !$0.isCompleted && $0.date >= today }
            .sorted { $0.date < $1.date }
    }

    /// Whether the slot `templateId`'s recurrence has on `day` is done.
    func isSlotDone(of templateId: String, on day: Date = .now) -> Bool {
        scheduledWorkout(id: Recurrence.planId(template: templateId, day: DateFormatter.ymd.string(from: day)))?.isCompleted == true
    }

    /// Make `plan` the slot of `templateId`'s recurrence on its day (`Recurrence.planId`),
    /// or, with nil, a plan of its own. A provider's plan is taken over for it.
    func setSeries(_ plan: WorkoutRecord, templateId: String?) {
        let plan = plan.isProvidersPlan ? takeOver(plan) : plan
        plan.id = templateId.map { Recurrence.planId(template: $0, day: DateFormatter.ymd.string(from: plan.date)) }
            ?? "local:\(UUID().uuidString)"
        plan.templateId = templateId
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    /// Make a provider's open plan the app's own; the provider's id stays as its external
    /// ref. A new row, never the old one relabelled: every sync, on any device, replaces the
    /// provider's rows, and one that hasn't heard of this yet would delete it with them. Its
    /// fresh copy of the provider's row then collapses into this one (`dedupeWorkouts`).
    private func takeOver(_ plan: WorkoutRecord) -> WorkoutRecord {
        let own = WorkoutRecord(
            id: "local:\(UUID().uuidString)", source: "local", date: plan.date, sport: plan.sport, name: plan.name,
            externalRefsJSON: plan.externalRefsJSON, startMinute: plan.startMinute, isPlanned: true,
            targetDurationMinutes: plan.targetDurationMinutes, targetDistanceMeters: plan.targetDistanceMeters,
            targetTSS: plan.targetTSS, stepsJSON: plan.stepsJSON, notes: plan.notes, poolLengthMeters: plan.poolLengthMeters)
        own.plannedDate = plan.plannedDate
        own.plannedStartMinute = plan.plannedStartMinute
        own.setExternalRef(target: plan.source, externalId: Self.rawId(plan.id))
        context.insert(own)
        context.delete(plan)
        return own
    }

    /// The last times `workout`'s template was done before it, latest first.
    func previousRuns(of workout: WorkoutRecord, count: Int = 8) -> [WorkoutRecord] {
        guard let templateId = workout.templateId else { return [] }
        let id = workout.id, date = workout.date
        var descriptor = FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && $0.isCompleted && $0.templateId == templateId && $0.id != id && $0.date <= date },
            sortBy: [SortDescriptor(\.date, order: .reverse)])
        descriptor.fetchLimit = count
        return (try? context.fetch(descriptor)) ?? []
    }

    /// Clear the `target` external ref on any open, locally-authored plan within
    /// `[from, to]` whose recorded id is *not* in `present` — i.e. the athlete
    /// deleted TriGenius's copy on the provider. Dropping the dead ref lets
    /// `reconcileWriteTarget` re-create the plan (local plans are the source of
    /// truth). `present` is the set of ids the provider currently has in the window.
    func clearStaleWriteRefs(target: String, present: Set<String>, from: Date, to: Date) {
        let cal = Calendar.current
        let lo = cal.startOfDay(for: from)
        let hi = cal.startOfDay(for: to)
        let plans = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && !$0.isCompleted && $0.source == "local" && $0.date >= lo && $0.date <= hi }
        ))) ?? []
        var changed = false
        for p in plans {
            guard let ref = p.externalRefs[target], !present.contains(ref) else { continue }
            p.setExternalRef(target: target, externalId: nil)
            changed = true
        }
        if changed { try? context.save(); markChanged(thresholdInputs: false) }
    }

    /// External ids already referenced for `target` by locally-authored plans — used
    /// to skip re-mirroring a provider's copy of a workout TriGenius itself pushed
    /// there (which would otherwise appear twice).
    func externalRefIds(target: String, source: String) -> Set<String> {
        let plans = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned && $0.source == source }
        ))) ?? []
        return Set(plans.compactMap { $0.externalRefs[target] })
    }

    /// Every external id still referenced for `target` by a planned row (any
    /// source) — the live set `reconcileWriteTarget` keeps when pruning. Anything a
    /// target has scheduled outside this set is an orphan: a plan since deleted, or a
    /// ref lost to a store reset. Folded completed rows keep `isPlanned`, so a
    /// finished workout's ref is retained and never pruned mid-flight.
    func liveExternalRefIds(target: String) -> Set<String> {
        let plans = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
            predicate: #Predicate { $0.isPlanned }
        ))) ?? []
        return Set(plans.compactMap { $0.externalRefs[target] })
    }

    /// Record (or clear) a plan's external id for a write target.
    func setExternalRef(id: String, target: String, externalId: String?) {
        guard let r = (try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })))?.first else { return }
        r.setExternalRef(target: target, externalId: externalId)
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    /// Reschedule a planned workout to a new day. Returns the updated record.
    @discardableResult
    func moveScheduledWorkout(id: String, to newDate: Date) -> WorkoutRecord? {
        let record = try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })
        ).first
        guard let record else { return nil }
        let day = Calendar.current.startOfDay(for: newDate)
        record.plannedDate = day
        if !record.isCompleted { record.date = day }
        try? context.save()
        markChanged(thresholdInputs: false)
        return record
    }

    /// Update a planned workout's content in place (date untouched). Only non-nil
    /// arguments are applied; `targetTSS` is double-optional so `.some(nil)` clears
    /// it while `nil` leaves it unchanged. Returns the updated record.
    @discardableResult
    func updateScheduledContent(id: String, sport: String? = nil, name: String? = nil,
                                targetDurationMinutes: Double? = nil, targetDistanceMeters: Double? = nil,
                                targetTSS: Double?? = nil,
                                notes: String? = nil, stepsJSON: String? = nil,
                                poolLengthMeters: Double? = nil, deload: Deload.State? = nil) -> WorkoutRecord? {
        let record = try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })
        ).first
        guard let record else { return nil }
        if let sport { record.sport = sport }
        if let name { record.name = name }
        if let targetDurationMinutes { record.targetDurationMinutes = targetDurationMinutes }
        if let targetDistanceMeters { record.targetDistanceMeters = targetDistanceMeters }
        if let targetTSS { record.targetTSS = targetTSS }
        if let notes { record.notes = notes }
        if let stepsJSON { record.stepsJSON = stepsJSON }
        if let deload { record.deload = deload }
        if let poolLengthMeters { record.poolLengthMeters = poolLengthMeters > 0 ? poolLengthMeters : nil }
        try? context.save()
        markChanged(thresholdInputs: record.isCompleted)
        return record
    }

    /// Re-estimate every planned row's target TSS from its stored steps against
    /// the current thresholds. Plan edits recompute in place, but a threshold
    /// correction (or a historically mis-scored row) doesn't reach already-stored
    /// values — this is the Developer "Recompute planned TSS" action. Returns how
    /// many rows changed.
    func recomputePlannedTSS() -> Int {
        let plans = (try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.isPlanned })
        )) ?? []
        let thresholds = latestSnapshot()
        var changed = 0
        for plan in plans {
            let tss = PlannedTSS.estimate(
                compactSteps: WorkoutPayloadBuilder.parseSteps(plan.stepsJSON) ?? [],
                family: SportFamily(sportKey: plan.sport),
                thresholds: thresholds
            )
            if plan.targetTSS != tss {
                plan.targetTSS = tss
                changed += 1
            }
        }
        guard changed > 0 else { return 0 }
        try? context.save()
        markChanged(thresholdInputs: false)
        return changed
    }

    /// Set (or clear) a planned workout's local time-of-day, in minutes after
    /// midnight. Returns the updated record.
    @discardableResult
    func setScheduledStartMinute(id: String, minute: Int?) -> WorkoutRecord? {
        let record = try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })
        ).first
        guard let record else { return nil }
        record.plannedStartMinute = minute
        if !record.isCompleted { record.startMinute = minute }
        try? context.save()
        markChanged(thresholdInputs: false)
        return record
    }

    /// Remove a planned workout by id. Of a completed one the activity stays, on the row
    /// of its own that the next sync finds it by.
    func deleteScheduledWorkout(id: String) {
        guard let record = try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })
        ).first else { return }
        if record.isCompleted {
            unfold(record)
            // Without a completion link the row is all there is of the activity.
            guard !record.isCompleted else { return }
        }
        context.delete(record)
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    /// Delete one workout row outright by id (debug action). Used by the detail
    /// view's debug-mode delete to force a clean re-create on the next re-sync —
    /// confirming the ingest path actually rebuilds the record. Returns whether a
    /// row was removed.
    @discardableResult
    func deleteActivity(id: String) -> Bool {
        guard let record = try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })
        ).first else { return false }
        context.delete(record)
        try? context.save()
        markChanged()
        return true
    }

    /// Blacklist a completed activity and drop its row — `ingest` then skips this id
    /// on every future sync, so the workout stays hidden (see `IgnoredWorkouts`). For
    /// a duplicate session recorded on a second device. No-op if the row is missing.
    func ignoreActivity(id: String) {
        guard let record = (try? context.fetch(
            FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.id == id })))?.first else { return }
        IgnoredWorkouts.add(IgnoredWorkout(
            id: record.id, name: record.name, date: record.date,
            sport: record.sport, source: record.source))
        context.delete(record)
        try? context.save()
        markChanged()
    }

    /// Remove a workout from the blacklist. The row reappears on the next full
    /// re-sync of its source (the caller triggers that — an incremental sync won't
    /// re-fetch past its watermark).
    func restoreIgnoredWorkout(id: String) {
        IgnoredWorkouts.remove(id: id)
    }

    /// Replace all `source`-originated OPEN plans within `[from, to]` with a fresh
    /// batch — used when re-syncing the Garmin calendar so device-side deletions are
    /// reflected. Completed rows (even folded plans) and locally-authored plans from
    /// other sources are untouched, and a plan still there keeps its locally-set time of day.
    func replaceScheduled(source: String, from: Date, to: Date, with workouts: [IngestedScheduledWorkout]) {
        let cal = Calendar.current
        let lo = cal.startOfDay(for: from)
        let hi = cal.startOfDay(for: to)
        let stale = (try? context.fetch(
            FetchDescriptor<WorkoutRecord>(
                predicate: #Predicate { $0.source == source && $0.isPlanned && !$0.isCompleted && $0.date >= lo && $0.date <= hi }
            )
        )) ?? []
        let kept = Set(workouts.map(\.id)), gone = stale.filter { !kept.contains($0.id) }
        if !gone.isEmpty {
            for r in gone { context.delete(r) }
            try? context.save()
            markChanged()
        }
        ingestScheduled(workouts)
    }
}
