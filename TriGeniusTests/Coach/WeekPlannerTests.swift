import Testing
import Foundation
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

@MainActor private func propose(_ replies: [String]) async throws -> (proposals: [WeekPlanner.Proposal], messages: [String]) {
    var messages: [String] = []
    let proposals = try await WeekPlanner().propose(for: layout, memory: CoachMemory()) { message in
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
        _ = try await WeekPlanner().propose(for: layout, memory: CoachMemory()) { _ in
            calls += 1
            throw URLError(.notConnectedToInternet)
        }
        Issue.record("must throw")
    } catch WeekPlanner.Failure.unreachable {
        #expect(calls == 1)
    }
}
