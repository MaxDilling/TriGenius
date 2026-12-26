import Foundation
import SwiftData
import Testing
@testable import TriGenius

// The freeze and the series against a target that can fail: what is stored, what is sent,
// and what the next reconcile does about it. No provider is called.

@MainActor
private final class StubTarget: WorkoutSyncTarget {
    let target = AppSettings.storedWriteTarget()
    var available = true
    var succeeds = true
    var updates: [PlannedWorkout] = []
    var moves: [String] = []
    /// Runs while an update is under way.
    var duringUpdate: (() -> Void)?

    var isAvailable: Bool { get async { available } }
    private var result: WorkoutWriteResult { succeeds ? .init(success: true, externalId: "ref", message: "") : .failure("offline") }
    func schedule(_ workout: PlannedWorkout) async -> WorkoutWriteResult { result }
    func update(externalId: String, _ workout: PlannedWorkout) async -> WorkoutWriteResult {
        updates.append(workout)
        let result = result
        let action = duringUpdate
        duringUpdate = nil
        action?()
        return result
    }
    func move(externalId: String, to date: String, from: String?) async -> WorkoutWriteResult {
        moves.append(date)
        return result
    }
    func delete(externalId: String) async -> WorkoutWriteResult { result }
}

@MainActor
struct PlanFreezeTests {
    private let store: TrainingDataStore
    private let target = StubTarget()
    private let sync: DataSyncCoordinator
    private let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!

    init() throws {
        let store = TrainingDataStore(container: try ModelContainer(
            for: TrainingDataStore.schema,
            configurations: ModelConfiguration(schema: TrainingDataStore.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
        self.store = store
        sync = DataSyncCoordinator(store: store) { [target] _ in target }
    }

    /// Tomorrow's run of 60 minutes, to be lightened; `ref` as if it was on the target.
    private func plan(ref: String? = "ref", source: String = "local") {
        store.ingestScheduled([IngestedScheduledWorkout(
            id: "\(source):run", source: source, date: tomorrow, sport: "running", name: "Run", targetDurationMinutes: 60,
            targetTSS: 60, notes: "", stepsJSON: #"[{"type":"interval","duration_seconds":3600}]"#, deload: .on)])
        if let ref { store.setExternalRef(id: "\(source):run", target: target.target.refKey, externalId: ref) }
    }
    private var stored: WorkoutRecord? { store.scheduledWorkout(id: "local:run") }
    private func seconds(_ steps: Any?) -> Int? { (steps as? [[String: Any]])?.first?["duration_seconds"] as? Int }
    private var storedSeconds: Int? { stored.flatMap { seconds(WorkoutPayloadBuilder.parseSteps($0.stepsJSON)) } }
    private var sentSeconds: [Int?] { target.updates.map { seconds($0.workoutData["steps"]) } }

    // 60 min × 0.65 = 39 → 40 min, in steps of 5.

    @Test func aFailedPushLeavesThePlanDueAndIsRepeated() async {
        plan()
        target.succeeds = false
        await sync.reconcileWriteTarget(target.target)
        #expect(storedSeconds == 3600 && stored?.deload == .on)

        target.succeeds = true
        await sync.reconcileWriteTarget(target.target)
        #expect(storedSeconds == 2400 && stored?.deload == .applied && stored?.targetDurationMinutes == 40)

        await sync.reconcileWriteTarget(target.target)
        // The same version both times, and none once it is stored.
        #expect(sentSeconds == [2400, 2400])
    }

    @Test func nothingIsCutWhileTheTargetIsUnavailable() async {
        plan()
        target.available = false
        await sync.reconcileWriteTarget(target.target)
        #expect(target.updates.isEmpty && storedSeconds == 3600 && stored?.deload == .on)
    }

    @Test func aPlanTheTargetNeverHadIsCutWithoutIt() async {
        plan(ref: nil)
        target.available = false
        await sync.reconcileWriteTarget(target.target)
        #expect(storedSeconds == 2400 && stored?.deload == .applied)
    }

    @Test func aChangeDuringThePushIsKeptAndSent() async {
        plan()
        target.duringUpdate = { [store] in store.updateScheduledContent(id: "local:run", deload: .off) }
        await sync.reconcileWriteTarget(target.target)
        #expect(storedSeconds == 3600 && stored?.deload == .off)
        #expect(sentSeconds == [2400, 3600])
    }

    @Test func aPlanDeletedDuringThePushStaysDeleted() async {
        plan()
        target.duringUpdate = { [store] in store.deleteScheduledWorkout(id: "local:run") }
        await sync.reconcileWriteTarget(target.target)
        #expect(stored == nil)
    }

    @Test func switchedToLighterWithoutAConnectionItWaits() async throws {
        plan()
        store.updateScheduledContent(id: "local:run", deload: .off)
        target.succeeds = false
        guard case .success(let outcome)? = await sync.updatePlan(id: "local:run", workoutData: ["name": "Easy Run"], deload: .on) else {
            Issue.record("rejected"); return
        }
        #expect(!outcome.pushed)
        #expect(stored?.name == "Easy Run" && storedSeconds == 3600 && stored?.deload == .on)
    }

    // MARK: Series

    @Test func aWaitingPlanOnTheTargetMovesThere() async throws {
        store.ingestScheduled([IngestedScheduledWorkout(
            id: "local:run", source: "local", date: tomorrow, sport: "running", name: "Run", targetDurationMinutes: 60,
            targetTSS: 60, notes: "",
            stepsJSON: #"[{"type":"interval","duration_seconds":3600,"target_type":"pace","target_percent":95}]"#)])
        store.setExternalRef(id: "local:run", target: target.target.refKey, externalId: "ref")
        let later = try #require(Calendar.current.date(byAdding: .day, value: 20, to: tomorrow))
        #expect(stored?.isHeld == true)
        let moved = await sync.movePlan(id: "local:run", to: later)
        #expect(moved != nil && target.moves == [DateFormatter.ymd.string(from: later)] && target.updates.isEmpty)
        #expect(stored?.date == later)
    }

    @Test func aProvidersPlanDoesNotRepeat() async {
        plan(source: "garmin")
        let rule = Recurrence(weekdays: [1, 2, 3, 4, 5, 6, 7], start: DateFormatter.ymd.string(from: tomorrow))
        let errors = await sync.repeatPlan(id: "garmin:run", rule: rule)
        #expect(errors.count == 1 && store.templates().isEmpty)
        #expect(store.scheduledWorkout(id: "garmin:run") != nil)
    }

    @Test func onlyTheReconcileAfterASyncExtendsASeries() async throws {
        let template = WorkoutTemplate()
        #expect(store.saveTemplate(["name": "Run", "sport": "running", "duration_minutes": 30], replacing: template).isEmpty)
        store.setRecurrence(Recurrence(weekdays: [1, 2, 3, 4, 5, 6, 7], start: DateFormatter.ymd.string(from: tomorrow)), of: template)
        await sync.reconcileWriteTarget(target.target, extendingSeries: false)
        #expect(store.seriesRows(templateId: template.id).isEmpty)
        target.available = false
        await sync.reconcileWriteTarget(target.target)
        #expect(store.seriesRows(templateId: template.id).count == 28)
    }

    /// The same slot from two devices, one with another start time: the changed one wins
    /// whichever comes first.
    @Test(arguments: [true, false]) func aChangedStartTimeSurvivesTheMerge(changedFirst: Bool) throws {
        let template = WorkoutTemplate()
        #expect(store.saveTemplate(["name": "Run", "sport": "running", "duration_minutes": 30], replacing: template).isEmpty)
        let day = DateFormatter.ymd.string(from: tomorrow)
        store.setRecurrence(Recurrence(weekdays: [1, 2, 3, 4, 5, 6, 7], start: day, startMinute: 1080), of: template)
        for minute in changedFirst ? [420, 1080] : [1080, 420] {
            let row = WorkoutRecord(id: Recurrence.planId(template: template.id, day: day), source: "local", date: tomorrow, sport: template.sport,
                                    name: template.name, startMinute: minute, isPlanned: true,
                                    targetDurationMinutes: 30, stepsJSON: WorkoutPayloadBuilder.stepsJSON(template.workoutData["steps"] as? [[String: Any]] ?? []))
            row.plannedStartMinute = minute
            store.context.insert(row)
        }
        try store.context.save()
        store.deduplicate()
        #expect(store.seriesRows(templateId: template.id).count == 1)
        #expect(store.scheduledWorkout(id: Recurrence.planId(template: template.id, day: day))?.startMinute == 420)
    }

    // MARK: Expected load

    /// A plan that waits for its deload counts in the week as it will be after the cut.
    @Test func theWeekCountsThePlanAsItWillBe() async throws {
        plan()
        store.context.insert(WorkoutRecord(id: "garmin:1", source: "garmin", date: tomorrow.addingTimeInterval(-3 * 86_400), sport: "running", name: "Run",
                                           isCompleted: true, durationMinutes: 60, tss: 60))
        let before = try #require(store.asExpected([stored].compactMap(\.self)).first)
        #expect(storedSeconds == 3600)
        let snapshot = (before.resolvedTargetTSS, before.plannedDurationMinutes, before.targetDurationMinutes)
        let forecast = PMCEngine.current(store: store).forecast.last?.ctl
        await sync.reconcileWriteTarget(target.target)
        let after = try #require(stored)
        #expect(snapshot == (after.resolvedTargetTSS, after.plannedDurationMinutes, after.targetDurationMinutes))
        #expect(try #require(forecast) > 0 && forecast == PMCEngine.current(store: store).forecast.last?.ctl)
        #expect(store.asExpected([after]).first === after)
    }

    /// A lightened session is listed, but four full ones stay to build on.
    @Test func lighterSessionsAreMarkedAndDontCount() throws {
        for offset in 1...7 {
            let day = Calendar.current.date(byAdding: .day, value: -offset, to: Calendar.current.startOfDay(for: .now))!
            let row = WorkoutRecord(id: "local:\(offset)", source: "local", date: day, sport: "running", name: "Run", isPlanned: true, isCompleted: true,
                                    durationMinutes: 40, detailsJSON: #"{"name":"Run","sport":"running","duration_minutes":40}"#)
            row.deload = offset <= 2 ? .applied : .season
            store.context.insert(row)
        }
        try store.context.save()
        let lines = TrainingContext.recentLines(family: .run, store: store, now: .now)
        #expect(lines.map { $0.contains(TrainingContext.lighterMark) } == [true, true, false, false, false, false])
    }
}
