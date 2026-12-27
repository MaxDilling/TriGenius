import Foundation
import Testing
@testable import TriGenius

/// A date the model got wrong is told to it, never replaced by another one.
@MainActor
struct ToolInputTests {
    private func ymd(_ date: Date?) -> String? { date.map(DateFormatter.ymd.string(from:)) }

    @Test func daysAreReadOrRefused() throws {
        #expect(ymd(try ["date": "2026-12-27"].day("date")) == "2026-12-27")
        #expect(try [:].day("date") == nil)
        #expect(try ["date": NSNull()].day("date") == nil)
        #expect(throws: ToolInputError.self) { try ["date": "last monday"].day("date") }
        #expect(throws: ToolInputError.self) { try ["start_date": "2026-12-27", "end_date": "2026-12-26"].days { $0 } }
    }

    @Test func getWorkoutsRefusesAnInvalidDate() async {
        await #expect(throws: ToolInputError.self) {
            _ = try await WorkoutSchedulingToolHandler(onCard: { _ in }).execute(name: "get_workouts", arguments: ["start_date": "last monday"])
        }
    }
}
