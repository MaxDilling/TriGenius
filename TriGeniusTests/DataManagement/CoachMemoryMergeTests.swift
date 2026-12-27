import Foundation
import SwiftData
import Testing
@testable import TriGenius

/// The athlete's profile under writes from another device: `other` is a second context on
/// the same store, saving under CloudKit's kind of author.
@MainActor
final class CoachMemoryMergeTests {
    private let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).store")
    private let store: TrainingDataStore
    private let other: ModelContext

    init() throws {
        let container = try ModelContainer(
            for: TrainingDataStore.schema,
            configurations: ModelConfiguration(schema: TrainingDataStore.schema, url: url, cloudKitDatabase: .none))
        store = TrainingDataStore(container: container)
        other = ModelContext(container)
        other.author = "import"
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    private func fromOther<T: PersistentModel>(_ type: T.Type, _ edit: (T) -> Void) throws {
        edit(try #require(try other.fetch(FetchDescriptor<T>()).first))
        try other.save()
    }

    // MARK: Writes of a running app

    @Test func profileKeepsAnImportedField() throws {
        let memory = CoachMemory(store: store)
        memory.updateProfile { $0.goals = ["Marathon"] }
        try fromOther(ProfileRecord.self) { $0.goals.append("Ironman") }
        memory.updateProfile { $0.name = "Kim" }
        #expect(store.coachProfile().goals == ["Marathon", "Ironman"])
        #expect(store.coachProfile().name == "Kim")
        #expect(memory.userProfile.goals == ["Marathon", "Ironman"])
    }

    @Test func weeklyStructureKeepsAnImportedField() throws {
        let memory = CoachMemory(store: store)
        memory.updateWeeklyStructure { $0.maxHours = 8 }
        try fromOther(WeeklyStructureRecord.self) { $0.sports = ["bike", "run"]; $0.maxHours = 12 }
        memory.updateWeeklyStructure { $0.preferredRestDay = "monday" }
        #expect(store.coachWeeklyStructure().sports == [.bike, .run])
        #expect(store.coachWeeklyStructure().maxHours == 12)
        #expect(store.coachWeeklyStructure().preferredRestDay == "monday")
    }

    @Test func preferencesKeepAnImportedEntry() throws {
        let memory = CoachMemory(store: store)
        memory.updatePreferences { $0.trainingPreferences = ["strides"] }
        try fromOther(PreferencesRecord.self) { $0.trainingPreferences.append("hills") }
        memory.updatePreferences { $0.trainingPreferences.append("track") }
        #expect(store.coachPreferences().trainingPreferences == ["strides", "hills", "track"])
    }

    @Test func sportKeepsAnImportedInjury() throws {
        let memory = CoachMemory(store: store)
        memory.updateSportProgress(sport: "strength") { $0.currentLevel = "beginner" }
        let injury = try #require(InjuryImpact(from: ["injury": "knee", "impact": "no squats"]))
        try fromOther(SportProgressRecord.self) { $0.injuriesAffecting = [injury] }
        memory.updateSportProgress(sport: "strength") { $0.trainingPlace = "gym" }
        let strength = store.coachSportProgress().progress(for: "strength")
        #expect(strength.injuriesAffecting.map(\.injury) == ["knee"])
        #expect(strength.trainingPlace == "gym")
    }

    @Test func anImportReachesTheRunningApp() throws {
        let memory = CoachMemory(store: store)
        memory.updateProfile { $0.name = "Kim" }
        store.settleRemoteChanges()
        try fromOther(ProfileRecord.self) { $0.goals = ["Ironman"] }
        store.settleRemoteChanges()
        #expect(memory.userProfile.goals == ["Ironman"])
    }

    /// CloudKit exports the attributes a transaction updated, so an unchanged one must not
    /// be among them.
    @Test func onlyTheChangedFieldIsSaved() throws {
        let memory = CoachMemory(store: store)
        memory.updateProfile { $0.name = "Kim"; $0.goals = ["Marathon"] }
        memory.updateProfile { $0.motivation = "health" }
        #expect(try lastUpdate(ProfileRecord.self) == [\.motivation])

        memory.updateWeeklyStructure { $0.chooseSports([.swim, .bike, .run]); $0.sportFloors = [.swim: 50, .run: 80, .bike: 100] }
        for hours in 5...9 {
            memory.updateWeeklyStructure { $0.maxHours = hours }
            #expect(try lastUpdate(WeeklyStructureRecord.self) == [\.maxHours])
        }

        let injury = try #require(InjuryImpact(from: ["injury": "knee", "impact": "no squats"]))
        let limitation = try #require(Limitation(from: ["item": "no jumps"]))
        memory.updateSportProgress(sport: "strength") {
            $0.injuriesAffecting = [injury]; $0.limitations = [limitation]; $0.excludedAreas = ["knees"]
        }
        for place in ["gym", "home", "gym"] {
            memory.updateSportProgress(sport: "strength") { $0.trainingPlace = place }
            #expect(try lastUpdate(SportProgressRecord.self) == [\.trainingPlace])
        }
    }

    private func lastUpdate<T: PersistentModel>(_ type: T.Type) throws -> Set<PartialKeyPath<T>> {
        let last = try #require(try store.context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).last)
        for case .update(let update as DefaultHistoryUpdate<T>) in last.changes { return Set(update.updatedAttributes) }
        return []
    }

    // MARK: Season plan

    @Test func eventEditKeepsTheCoachsChange() {
        let opened = ATPEventInput(id: "1", name: "Race", date: .now, eventType: .triOlympic, priority: .b, targetCTL: nil,
                                   notes: "", legs: ATPEventType.triOlympic.defaultLegs)
        var stored = opened, edited = opened
        stored.priority = .a
        stored.eventType = .triSprint
        stored.legs = ATPEventType.triSprint.defaultLegs
        edited.name = "City race"
        var expected = stored
        expected.name = "City race"
        #expect(edited.changes(since: opened, onto: stored) == expected)
    }

    @Test func setupEditKeepsTheCoachsChange() {
        let opened = ATPParams(startDate: .now, startingCTL: 40, methodology: .weeklyTSS, recoveryCycle: 4,
                               maxRampRate: 7, weeklyAverageTSS: 500)
        var stored = opened, edited = opened
        stored.weeklyAverageTSS = 450
        edited.startingCTL = nil
        var expected = stored
        expected.startingCTL = nil
        #expect(edited.changes(since: opened, onto: stored) == expected)
    }

    @Test func savingAnEventAgainChangesOnlyTheField() throws {
        var event = ATPEventInput(id: "1", name: "Race", date: .now, eventType: .triOlympic, priority: .b, targetCTL: nil,
                                  notes: "", legs: ATPEventType.triOlympic.defaultLegs)
        store.upsertATPEvent(event)
        event.priority = .a
        store.upsertATPEvent(event)
        #expect(try lastUpdate(ATPEvent.self) == [\.priority])
    }

    /// The goals of finished weeks are written once: other hours and a new season leave them.
    @Test func finishedWeeksKeepTheirGoal() throws {
        let cal = Calendar.current, monday = TrainingVolume.weekStart(of: .now)
        func week(_ n: Int) throws -> Date { TrainingVolume.weekStart(of: try #require(cal.date(byAdding: .weekOfYear, value: n, to: monday))) }
        store.saveATPParams(ATPParams(startDate: try week(-6), startingCTL: 40, methodology: .targetCTL, recoveryCycle: 4,
                                      maxRampRate: 5, weeklyAverageTSS: 0))
        store.keepFinishedWeeks()
        let kept = store.finishedWeeks()
        #expect(kept.map(\.weekStart) == (try (-6 ... -1).map(week)))
        store.upsertATPEvent(ATPEventInput(id: "1", name: "Race", date: try week(20), eventType: .marathon, priority: .a, targetCTL: 60, notes: ""))
        store.setATPOverride(weekStart: try week(-1), pinnedTSS: 0)
        #expect(store.atpOverrides().isEmpty)
        #expect(store.finishedWeeks() == kept)
        let running = try #require(store.atpParams())
        store.startATPSeason(running)
        store.startATPSeason(running)
        #expect(store.atpSeasons().map(\.startDate) == [running.startDate, monday])
        #expect(store.atpParams()?.id == store.atpSeasons().last?.id)
        #expect(store.finishedWeeks() == kept)
        store.deleteATPSeason(id: try #require(store.atpParams()).id)
        store.deleteATPSeason(id: running.id)
        #expect(store.atpSeasons().map(\.id) == [running.id])
    }

    /// One tap raises every number of the plan, once: a second one, or a second device's, changes nothing.
    @Test func strengthJoinsThePlanOnce() throws {
        let memory = CoachMemory(store: store), monday = TrainingVolume.weekStart(of: .now)
        store.saveATPParams(ATPParams(startDate: monday, startingCTL: 40, methodology: .targetCTL, recoveryCycle: 4,
                                      maxRampRate: 5, weeklyAverageTSS: 450))
        store.upsertATPEvent(ATPEventInput(id: "1", name: "Race", date: .now, eventType: .marathon, priority: .a, targetCTL: 60, notes: ""))
        store.setATPOverride(weekStart: monday, pinnedTSS: 300)
        // The question about sports alone leaves an existing plan as it is.
        memory.chooseSports([.run, .strength])
        #expect(memory.weeklyStructure.strengthShare == nil)
        #expect(store.atpEvents().first?.targetCTL == 60)
        for share in [0.25, 0.5] {
            memory.includeStrength(share: share)
            #expect(memory.weeklyStructure.strengthShare.map { abs($0 - 0.25) < 1e-9 } == true)
            #expect(store.coachWeeklyStructure() == memory.weeklyStructure)
            #expect(store.atpParams()?.startingCTL == 53)   // 53.3
            #expect(store.atpParams()?.weeklyAverageTSS == 600)
            #expect(store.atpParams()?.maxRampRate == 7)   // 6.67, up
            #expect(store.atpEvents().first?.targetCTL == 80)
            #expect(store.atpOverrides().map(\.pinnedTSS) == [400])
        }
    }

    /// A run of 60 min at threshold pace is 100 TSS: of a race week pinned to 250 only the other 150 grow, to 200.
    @Test func aPinnedRaceWeekGrowsByItsTrainingOnly() throws {
        let memory = CoachMemory(store: store), monday = TrainingVolume.weekStart(of: .now)
        let raceWeek = try #require(Calendar.current.date(byAdding: .weekOfYear, value: 10, to: monday))
        let race = ATPEventInput(id: "1", name: "Race", date: try #require(Calendar.current.date(byAdding: .day, value: 6, to: raceWeek)),
                                 eventType: .run5k10k, priority: .a, targetCTL: 60, notes: "",
                                 legs: [RaceLeg(sport: .run, distanceMeters: 12_000, goalMinutes: 60)])
        store.saveATPParams(ATPParams(startDate: monday, startingCTL: 40, methodology: .targetCTL, recoveryCycle: 4,
                                      maxRampRate: 5, weeklyAverageTSS: 0))
        store.setManualMetric(key: "lactate_threshold_speed", value: 1000.0 / 300, unit: "m/s", date: monday)
        store.upsertATPEvent(race)
        store.setATPOverride(weekStart: raceWeek, pinnedTSS: 250)
        memory.chooseSports([.run, .strength])
        #expect(abs(store.raceLoad(race).reduce(0) { $0 + $1.tss } - 100) < 0.5)
        memory.includeStrength(share: 0.25)
        #expect(store.atpOverrides().map(\.pinnedTSS) == [300])
    }

    @Test func aNewAthleteWithStrengthStartsWithAShare() {
        let memory = CoachMemory(store: store)
        memory.chooseSports([.bike, .strength])
        #expect(memory.weeklyStructure.strengthShare.map { abs($0 - 0.2) < 1e-9 } == true)
    }

    // MARK: Two rows for one athlete

    /// Both insertion orders: the result must not hang on which row a device holds first.
    private func merged<T: PersistentModel>(_ rows: [() -> T], check: (T) -> Void) throws {
        for order in [rows, rows.reversed()] {
            try store.context.delete(model: T.self)
            for row in order { store.context.insert(row()); try store.context.save() }
            store.deduplicate()
            let left = try store.context.fetch(FetchDescriptor<T>())
            #expect(left.count == 1)
            left.first.map(check)
        }
    }

    @Test func filledProfileWinsOverTheEmptyOne() throws {
        try merged([
            { ProfileRecord() },
            { let r = ProfileRecord(); r.name = "Kim"; r.goals = ["Ironman"]; return r },
            { let r = ProfileRecord(); r.motivation = "health"; return r },
        ]) {
            #expect($0.name == "Kim")
            #expect($0.goals == ["Ironman"])
            #expect($0.motivation == "health")
        }
    }

    @Test func sportsAnswerJoinsTheOtherSettings() throws {
        try merged([
            {
                let r = WeeklyStructureRecord()
                r.maxHours = 12
                r.sportRatio = ["swim": 0, "bike": 0.6, "run": 0.4]
                return r
            },
            {
                let r = WeeklyStructureRecord()
                r.sports = ["swim", "bike", "run"]
                r.sportRatio = ["swim": 0.2, "bike": 0.5, "run": 0.3]
                return r
            },
        ]) {
            #expect($0.maxHours == 12)
            #expect($0.sports == ["swim", "bike", "run"])
            #expect($0.sportRatio == ["swim": 0.2, "bike": 0.6, "run": 0.4])
        }
    }

    @Test func injuryWinsOverAnEmptySport() throws {
        let injury = try #require(InjuryImpact(from: ["injury": "knee", "impact": "no squats"]))
        try merged([
            { SportProgressRecord(sport: "running") },
            { let r = SportProgressRecord(sport: "running"); r.injuriesAffecting = [injury]; return r },
        ]) { (row: SportProgressRecord) in #expect(row.injuriesAffecting.map(\.injury) == ["knee"]) }
    }

    @Test func filledPreferencesWinOverEmptyOnes() throws {
        try merged([
            { PreferencesRecord() },
            { let r = PreferencesRecord(); r.trainingPreferences = ["hills"]; return r },
        ]) { (row: PreferencesRecord) in #expect(row.trainingPreferences == ["hills"]) }
    }
}
