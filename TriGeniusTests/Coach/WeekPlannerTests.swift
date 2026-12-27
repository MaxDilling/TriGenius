import Testing
import Foundation
import SwiftData
@testable import TriGenius

// The planner around the AI, fed canned replies: how a reply is read, that a refused one goes
// back exactly once with the reasons, and what is left out after that. No model is called.

private func day(_ ymd: String) -> Date { DateFormatter.ymd.date(from: ymd)! }
private let monday = day("2026-06-01")

private let layout: WeekLayout = {
    var input = WeekLayout.Input(today: monday)
    input.targets = [monday: [.bike: 100]]
    input.habits = [.bike: .init(sessionsPerWeek: 2, largestTSS: 100)]
    input.isDeeplyFatigued = true   // two easy slots
    return WeekLayout(input)
}()

/// An easy ride of `minutes` on every slot; untargeted it scores 0.71² × 100 an hour.
private func reply(_ minutes: [Int]) -> String {
    let sessions = zip(layout.slots, minutes).map { slot, minutes in
        """
        {"date": "\(DateFormatter.ymd.string(from: slot.date))", "reason": "Easy volume.",
         "workout_data": {"name": "Easy Ride", "sport": "cycling", "duration_minutes": \(minutes)}}
        """
    }
    return "Here is the plan:\n```json\n{\"sessions\": [\(sessions.joined(separator: ","))]}\n```"
}

/// Minutes at the assumed intensity for each slot's load.
private let fitting = layout.slots.map { Int(($0.tss / (0.71 * 0.71 * 100) * 60).rounded()) }

/// An athlete who was never asked for their sports, whatever this device holds.
@MainActor private func freshMemory() throws -> CoachMemory {
    CoachMemory(store: TrainingDataStore(container: try ModelContainer(
        for: TrainingDataStore.schema,
        configurations: ModelConfiguration(schema: TrainingDataStore.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))))
}

@MainActor private func propose(_ replies: [String]) async throws -> (proposals: [WeekPlanner.Proposal], messages: [String]) {
    var messages: [String] = []
    let proposals = try await WeekPlanner().propose(for: layout, memory: freshMemory()) { message in
        messages.append(message)
        return replies[messages.count - 1]
    }
    return (proposals, messages)
}

@Test @MainActor func weekPlanner_readsAReplyWrappedInProse() async throws {
    let (proposals, messages) = try await propose([reply(fitting)])
    #expect(proposals.map(\.date) == layout.slots.map(\.date))
    #expect(proposals.allSatisfy { $0.name == "Easy Ride" && $0.reason == "Easy volume." && !$0.isHard })
    // The reason stays with the session as its description.
    #expect(proposals.first?.workoutData["description"] as? String == "Easy volume.")
    #expect(messages.count == 1)
}

@Test @MainActor func weekPlanner_sendsARefusedAnswerBackOnce() async throws {
    let (proposals, messages) = try await propose([reply([20, 20]), reply(fitting)])
    #expect(messages.count == 2)
    #expect(messages[1].contains("DID NOT PASS") && messages[1].contains("Make the sessions longer"))
    #expect(proposals.count == layout.slots.count)
}

@Test @MainActor func weekPlanner_leavesOutWhatStillFails() async throws {
    let tooLong = [fitting[0], 170]
    let (proposals, messages) = try await propose([reply(tooLong), reply(tooLong)])
    #expect(messages.count == 2)
    #expect(proposals.map(\.date) == [layout.slots[0].date])
}

@Test @MainActor func weekPlanner_unreadableTwiceProposesNothing() async throws {
    await #expect(throws: WeekPlanner.Failure.self) { try await propose(["Sorry, I can't.", "Still not."]) }
}

@Test @MainActor func weekPlanner_unreachableIsNotRetried() async throws {
    var calls = 0
    do {
        _ = try await WeekPlanner().propose(for: layout, memory: freshMemory()) { _ in
            calls += 1
            throw URLError(.notConnectedToInternet)
        }
        Issue.record("must throw")
    } catch WeekPlanner.Failure.unreachable {
        #expect(calls == 1)
    }
}

/// What a short night or a loaded tissue may call into question: never a race, and never a
/// suggestion of the watch, which plans itself anew every day.
@Test @MainActor func weekPlanner_hardSessionsAreOnlyTheAthletesOwnPlans() throws {
    let store = TrainingDataStore(container: try ModelContainer(
        for: TrainingDataStore.schema,
        configurations: ModelConfiguration(schema: TrainingDataStore.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)))
    func plan(_ id: String, source: String, tss: Double = 200, isSuggestion: Bool = false) -> IngestedScheduledWorkout {
        IngestedScheduledWorkout(id: id, source: source, date: monday, sport: "cycling", name: id, targetDurationMinutes: 180,
                                 targetTSS: tss, notes: "", isAdaptiveSuggestion: isSuggestion)
    }
    store.ingestScheduled([plan("race:1", source: TrainingDataStore.raceSource),
                           plan("garmin:1", source: "garmin", isSuggestion: true)])
    #expect(WeekPlanner.hardSessionToday(store: store, now: monday) == nil)
    store.ingestScheduled([plan("local:1", source: "local"), plan("local:2", source: "local", tss: 30)])
    #expect(WeekPlanner.hardSessions(from: monday, to: monday, store: store).map(\.id) == ["local:1"])
}
