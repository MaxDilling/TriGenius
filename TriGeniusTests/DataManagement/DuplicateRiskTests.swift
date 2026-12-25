import Foundation
import SwiftData
import Testing
@testable import TriGenius

/// Which of the app's own writes make the store look for duplicates again.
@MainActor
struct DuplicateRiskTests {
    /// Whether `edit`, saved over one stored plan, counts as a duplicate risk.
    private func risk(_ edit: (ModelContext, WorkoutRecord) -> Void) throws -> Bool {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).store")
        let container = try ModelContainer(
            for: TrainingDataStore.schema,
            configurations: ModelConfiguration(schema: TrainingDataStore.schema, url: url, cloudKitDatabase: .none))
        defer { try? FileManager.default.removeItem(at: url) }
        let context = container.mainContext
        let plan = WorkoutRecord(id: "local:1", source: "local", date: .now, sport: "running", name: "Run", isPlanned: true)
        context.insert(plan)
        try context.save()
        let stored = try #require(try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>()).last)
        #expect(TrainingDataStore.mayDuplicate(stored))

        edit(context, plan)
        try context.save()
        let token = stored.token
        let new = try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>(predicate: #Predicate { $0.token > token }))
        #expect(!new.isEmpty)
        return new.contains(where: TrainingDataStore.mayDuplicate)
    }

    @Test func movingAPlanIsNoRisk() throws {
        #expect(try !risk { _, plan in plan.date = .distantFuture; plan.plannedDate = .distantFuture })
    }

    @Test func recordingAPushedIdIsARisk() throws {
        #expect(try risk { _, plan in plan.setExternalRef(target: "garmin", externalId: "4711") })
    }

    @Test func completingAPlanIsARisk() throws {
        #expect(try risk { _, plan in plan.isCompleted = true })
    }

    @Test func insertingARowIsARisk() throws {
        #expect(try risk { context, _ in context.insert(ATPWeekOverride(weekStart: .now, pinnedTSS: 100, note: "")) })
    }

    @Test func deletingAPlanIsNoRisk() throws {
        #expect(try !risk { context, plan in context.delete(plan) })
    }
}
