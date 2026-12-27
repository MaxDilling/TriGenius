import Foundation
import SwiftData

// MARK: - Annual Training Plan (ATP) store API
//
// What persists: a config per season, the events, sparse per-week overrides, and the
// finished weeks as they were planned (see `ATPModels.swift`). Reads return Sendable DTOs for the pure
// engine; every mutation posts `trainingDataDidChange` so derived views recompute.
// ATP is plan config, not time-series, so `deleteAllData()`
// leaves it intact.
extension TrainingDataStore {

    // MARK: Seasons

    private func atpConfigs() -> [ATPConfig] {
        (try? context.fetch(FetchDescriptor<ATPConfig>(sortBy: [SortDescriptor(\.startDate)]))) ?? []
    }

    /// Every season of the plan, ascending by start.
    func atpSeasons() -> [ATPParams] {
        atpConfigs().map {
            ATPParams(startDate: $0.startDate, startingCTL: $0.startingCTL,
                      methodology: $0.methodology, recoveryCycle: $0.recoveryCycle,
                      maxRampRate: $0.maxRampRate, weeklyAverageTSS: $0.weeklyAverageTSS, id: $0.id)
        }
    }

    /// The running season, else the first to come; nil when no plan exists yet.
    func atpParams(today: Date = .now) -> ATPParams? {
        let seasons = atpSeasons()
        return seasons.last { TrainingVolume.weekStart(of: $0.startDate) <= today } ?? seasons.first
    }

    /// Create or update the season `p.id`. The change applies from the running week on.
    func saveATPParams(_ p: ATPParams) {
        keepFinishedWeeks()
        let record = atpConfigs().first { $0.id == p.id } ?? {
            let record = ATPConfig(id: p.id, startDate: p.startDate, methodology: p.methodology)
            context.insert(record)
            return record
        }()
        record.startDate = p.startDate
        record.startingCTL = p.startingCTL
        record.methodology = p.methodology
        record.recoveryCycle = p.recoveryCycle
        record.maxRampRate = p.maxRampRate
        record.weeklyAverageTSS = p.weeklyAverageTSS
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    /// Start a season in the week of `p.startDate`, never before the running one; it ends the
    /// season before it. One that starts in the same week is replaced.
    func startATPSeason(_ p: ATPParams, today: Date = .now) {
        let monday = TrainingVolume.weekStart(of: max(p.startDate, today))
        var season = p
        season.startDate = monday
        season.id = atpSeasons().first { TrainingVolume.weekStart(of: $0.startDate) == monday }?.id
            ?? "season:\(DateFormatter.ymd.string(from: monday))"
        saveATPParams(season)
    }

    /// Remove a season; the one before it runs on. The last one left stays.
    func deleteATPSeason(id: String) {
        let configs = atpConfigs()
        guard configs.count > 1, let record = configs.first(where: { $0.id == id }) else { return }
        keepFinishedWeeks()
        context.delete(record)
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    // MARK: Finished weeks

    /// The weeks kept as they were planned, ascending.
    func finishedWeeks() -> [FinishedWeek] {
        ((try? context.fetch(FetchDescriptor<FinishedWeekRecord>(sortBy: [SortDescriptor(\.weekStart)]))) ?? []).map { r in
            FinishedWeek(weekStart: r.weekStart, goal: r.goal, isBreak: r.isBreak, plan: r.plannedLoad.flatMap { load in
                ATPPeriod(rawValue: r.period).map { .init(load: load, period: $0, isRecovery: r.isRecovery, isTaper: r.isTaper) }
            })
        }
    }

    /// Keep every finished week that isn't yet, with the goal and the plan it has now. Runs
    /// after a sync and before whatever could change them: the seasons, events, pins and the
    /// weekly hours.
    func keepFinishedWeeks(today: Date = .now) {
        let cal = Calendar.current
        let running = TrainingVolume.weekStart(of: today)
        guard let begin = [firstWorkoutDate, atpSeasons().first?.startDate].compactMap(\.self).min() else { return }
        let kept = Set(finishedWeeks().map(\.weekStart))
        var missing: [Date] = []
        var monday = TrainingVolume.weekStart(of: begin)
        while monday < running {
            if !kept.contains(monday) { missing.append(monday) }
            guard let next = cal.date(byAdding: .weekOfYear, value: 1, to: monday) else { break }
            monday = TrainingVolume.weekStart(of: next)
        }
        guard let first = missing.first else { return }
        let plan = ATPEngine.current(store: self, today: today)
        let weeks = Dictionary(plan?.weeks.map { ($0.weekStart, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        let goals = weekGoals(missing, scheduled: scheduledForGoals(from: first, to: running), atpPlan: plan)
        let breaks = pinnedBreaks
        for week in missing {
            context.insert(FinishedWeekRecord(FinishedWeek(
                weekStart: week, goal: goals[week] ?? 0, isBreak: breaks.contains(week),
                plan: weeks[week].map { .init(load: $0.plannedTSS, period: $0.period, isRecovery: $0.isRecovery, isTaper: $0.isTaper) }
            ), savedAt: today))
        }
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    // MARK: Events

    /// All ATP events, ascending by date.
    func atpEvents() -> [ATPEventInput] {
        let descriptor = FetchDescriptor<ATPEvent>(sortBy: [SortDescriptor(\.date, order: .forward)])
        return ((try? context.fetch(descriptor)) ?? []).map(\.input)
    }

    /// The season plan's weeks without their load, which alone needs the fitness history.
    /// Empty without a plan.
    func seasonLayout() -> [ATPWeekShell] {
        ATPPeriodization.seasons(atpSeasons(), events: atpEvents(), finished: finishedWeeks())
            .flatMap { season in season.shells.filter { season.contains($0.weekStart) } }
    }

    /// The Mondays of the season plan's recovery weeks. Never a taper or race week. Resolved
    /// once per store state: every row that names a plan's target asks.
    func recoveryWeeks() -> Set<Date> {
        let state = state()
        if let builtRecoveryWeeks, builtRecoveryWeeks.state == state { return builtRecoveryWeeks.weeks }
        let weeks = Set(seasonLayout().filter(\.isRecovery).map(\.weekStart))
        builtRecoveryWeeks = (state, weeks)
        return weeks
    }

    func atpEvent(id: String) -> ATPEventInput? {
        (try? context.fetch(FetchDescriptor<ATPEvent>(predicate: #Predicate { $0.id == id })))?.first?.input
    }

    /// Insert a new event or update the existing one with the same id.
    func upsertATPEvent(_ e: ATPEventInput) {
        keepFinishedWeeks()
        let id = e.id
        if let record = (try? context.fetch(
            FetchDescriptor<ATPEvent>(predicate: #Predicate { $0.id == id })))?.first {
            record.apply(e)
        } else {
            context.insert(ATPEvent(e))
        }
        syncRaceSlots()
    }

    /// Remove an event by id. No-op if it's gone.
    func deleteATPEvent(id: String) {
        guard let record = (try? context.fetch(
            FetchDescriptor<ATPEvent>(predicate: #Predicate { $0.id == id })))?.first else { return }
        keepFinishedWeeks()
        context.delete(record)
        syncRaceSlots()
    }

    // MARK: Race slots
    //
    // Every event owns one planned `WorkoutRecord` (`race:<event id>`, source
    // `raceSource`), so weekly targets, the PMC forecast, the calendar and manual
    // pairing see the race like any plan. The slot is derived from its event here
    // and nowhere else: its load resolves from the event at read time
    // (`WorkoutRecord.raceLoad`), plan CRUD refuses it, and it is never pushed to a
    // write target.

    nonisolated static let raceSource = "race"
    nonisolated static func raceSlotId(_ eventId: String) -> String { "\(raceSource):\(eventId)" }

    /// Bring every race slot in line with its event: create missing ones, carry
    /// name/date/start time over, and drop the slots of deleted events — splitting a
    /// linked activity back out first so it survives. Saves only on a change.
    func syncRaceSlots() {
        let source = Self.raceSource
        var slots = Dictionary(
            ((try? context.fetch(FetchDescriptor<WorkoutRecord>(predicate: #Predicate { $0.source == source }))) ?? [])
                .map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first })
        for event in (try? context.fetch(FetchDescriptor<ATPEvent>())) ?? [] {
            let id = Self.raceSlotId(event.id)
            let slot = slots.removeValue(forKey: id) ?? {
                let rec = WorkoutRecord(id: id, source: source, date: event.date, sport: "", name: "", isPlanned: true)
                context.insert(rec)
                return rec
            }()
            let legs = event.input.legs
            let sport = legs.count == 1 ? Self.sportKey(legs[0].sport) : "multi_sport"
            if slot.sport != sport { slot.sport = sport }
            if slot.name != event.name { slot.name = event.name }
            if slot.notes != event.notes { slot.notes = event.notes }
            if slot.plannedDate != event.date { slot.plannedDate = event.date }
            if slot.plannedStartMinute != event.startMinute { slot.plannedStartMinute = event.startMinute }
            if !slot.isCompleted, slot.date != event.date { slot.date = event.date }
            if !slot.isCompleted, slot.startMinute != event.startMinute { slot.startMinute = event.startMinute }
        }
        for orphan in slots.values {
            if orphan.isCompleted { unfold(orphan) }
            context.delete(orphan)
        }
        guard context.hasChanges else { return }
        try? context.save()
        markChanged()
    }

    private static func sportKey(_ family: SportFamily) -> String {
        switch family {
        case .swim: "swimming"
        case .bike: "cycling"
        case .run: "running"
        case .strength: "strength_training"
        case .other: "other"
        }
    }

    // MARK: Race load

    /// A race's expected load per leg, the one entry for every screen, the plan and the coach.
    func raceLoad(_ event: ATPEventInput) -> [RaceLegLoad] {
        RaceLoad.legs(event.legs, effort: event.effort, thresholds: latestSnapshot(), bikeSpeed: bikeRaceSpeed(for: event.legs))
    }

    /// The athlete's own bike race speed, resolved once per store state and only when one
    /// of `legs` needs it.
    func bikeRaceSpeed(for legs: [RaceLeg]) -> BikeRaceSpeed {
        guard legs.contains(where: { $0.sport == .bike && ($0.goalMinutes ?? 0) <= 0 }) else { return .typical }
        let today = Date.now
        let state = state(on: today)
        if let builtBikeRaceSpeed, builtBikeRaceSpeed.state == state { return builtBikeRaceSpeed.speed }
        let from = today.addingTimeInterval(-Double(BikeRaceSpeed.rideMaxAgeDays) * 86_400)
        let minutes = BikeRaceSpeed.rideMinMinutes
        let rides = ((try? context.fetch(FetchDescriptor<WorkoutRecord>(predicate: #Predicate {
            $0.isCompleted && $0.date >= from && $0.durationMinutes >= minutes
        }))) ?? []).flatMap(Self.bikeRides)
        let speed = BikeRaceSpeed.estimate(races: bikeRaces(today: today), rides: rides,
                                           ftp: latestSnapshot().cyclingFTP, today: today)
        builtBikeRaceSpeed = (state, speed)
        return speed
    }

    /// The rides that were an all-out race of the athlete's calendar: the activity linked
    /// to the race's slot, else the ride of that day over the race's bike distance.
    private func bikeRaces(today: Date) -> [BikeRaceSpeed.Ride] {
        atpEvents().filter { $0.date <= today && $0.effort == .race }.compactMap { event in
            guard let leg = event.legs.first(where: { $0.sport == .bike }) else { return nil }
            let slot = Self.raceSlotId(event.id)
            let linked = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
                predicate: #Predicate { $0.id == slot && $0.isCompleted })))?.first
            if let linked { return Self.bikeRides(linked).max { $0.distanceKm < $1.distanceKm } }
            let start = Calendar.current.startOfDay(for: event.date)
            guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return nil }
            let done = (try? context.fetch(FetchDescriptor<WorkoutRecord>(
                predicate: #Predicate { $0.isCompleted && $0.date >= start && $0.date < end }))) ?? []
            return BikeRaceSpeed.raceRide(among: done.flatMap(Self.bikeRides), legKm: leg.distanceMeters / 1000)
        }
    }

    /// The rides in one completed workout: itself, or the bike legs of a multisport session.
    private static func bikeRides(_ record: WorkoutRecord) -> [BikeRaceSpeed.Ride] {
        func ride(_ sport: String, km: Double, minutes: Double, details: [String: Any]) -> BikeRaceSpeed.Ride {
            .init(date: record.date, sport: sport, distanceKm: km, minutes: minutes, sessionMinutes: record.durationMinutes,
                  normalizedPower: Coerce.double((details["cycling"] as? [String: Any])?["normalized_power_w"]),
                  elevationGain: Coerce.double(details["elevation_gain_m"]))
        }
        if !record.segmentsJSON.isEmpty {
            return WorkoutSegments.decode(record.segmentsJSON).filter { $0.family == .bike }
                .map { ride($0.sport, km: $0.distanceKm, minutes: $0.durationMinutes, details: $0.details) }
        }
        guard SportFamily(sportKey: record.sport) == .bike, let details = record.detailsJSON.jsonObject else { return [] }
        return [ride(record.sport, km: record.distanceKm, minutes: record.durationMinutes, details: details)]
    }

    // MARK: Week overrides (sparse)

    /// All week overrides, ascending by week.
    func atpOverrides() -> [ATPWeekOverrideInput] {
        let descriptor = FetchDescriptor<ATPWeekOverride>(sortBy: [SortDescriptor(\.weekStart, order: .forward)])
        return ((try? context.fetch(descriptor)) ?? []).map {
            ATPWeekOverrideInput(weekStart: $0.weekStart, pinnedTSS: $0.pinnedTSS, note: $0.note)
        }
    }

    /// Pin a week's TSS (0 = rest/vacation), upserting by week start. The week is
    /// snapped to its Monday so the key is stable regardless of the day passed in. A
    /// finished week stays as it was.
    func setATPOverride(weekStart: Date, pinnedTSS: Double, note: String = "") {
        let monday = TrainingVolume.weekStart(of: weekStart)
        guard monday >= TrainingVolume.weekStart(of: .now) else { return }
        keepFinishedWeeks()
        if let existing = (try? context.fetch(
            FetchDescriptor<ATPWeekOverride>(predicate: #Predicate { $0.weekStart == monday })))?.first {
            existing.pinnedTSS = pinnedTSS
            existing.note = note
        } else {
            context.insert(ATPWeekOverride(weekStart: monday, pinnedTSS: pinnedTSS, note: note))
        }
        try? context.save()
        markChanged(thresholdInputs: false)
    }

    /// Remove a week's pin. No-op if none.
    func clearATPOverride(weekStart: Date) {
        let monday = TrainingVolume.weekStart(of: weekStart)
        guard monday >= TrainingVolume.weekStart(of: .now) else { return }
        keepFinishedWeeks()
        guard let record = (try? context.fetch(
            FetchDescriptor<ATPWeekOverride>(predicate: #Predicate { $0.weekStart == monday })))?.first else { return }
        context.delete(record)
        try? context.save()
        markChanged(thresholdInputs: false)
    }
}
