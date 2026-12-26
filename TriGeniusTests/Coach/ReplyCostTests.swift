import Foundation
import Testing
@testable import TriGenius

@MainActor
@Suite struct ReplyCostTests {
    private func brain(_ calls: [LLMCompletion?]) -> CoachBrain {
        let brain = CoachBrain(memory: CoachMemory())
        brain.setBackends(chat: ScriptedBackend(calls), plan: nil)
        return brain
    }

    private func round(cost: Double?) -> LLMCompletion {
        LLMCompletion(text: nil, toolCalls: [ToolCallRecord(name: "no_such_tool", arguments: [:])], cost: cost)
    }

    @Test func addsEveryCallBehindTheReply() async {
        let brain = brain([round(cost: 0.25), round(cost: nil), LLMCompletion(text: "Done", toolCalls: [], cost: 0.5),
                           LLMCompletion(text: "Free of cost data", toolCalls: [])])
        _ = await brain.sendMessage("Hi")
        #expect(brain.lastReplyCost == 0.75)
        _ = await brain.sendMessage("And now?")
        #expect(brain.lastReplyCost == nil)
    }

    @Test func aFailedReplyKeepsWhatWasReported() async {
        let brain = brain([round(cost: 0.25), nil])
        #expect(await brain.sendMessage("Hi").hasPrefix("Error"))
        #expect(brain.lastReplyCost == 0.25)
    }

    @Test func readsTheReportedCost() {
        typealias Backend = OpenAICompatibleBackend
        #expect(Backend.cost(ofUsage: ["cost": 0.0042, "is_byok": false, "cost_details": ["upstream_inference_cost": 0.0042]]) == 0.0042)
        #expect(Backend.cost(ofUsage: ["cost": 0.25, "is_byok": true, "cost_details": ["upstream_inference_cost": 0.5]]) == 0.75)
        #expect(Backend.cost(ofUsage: ["cost": 0.25, "is_byok": true]) == nil)
        #expect(Backend.cost(ofUsage: ["prompt_tokens": 12, "completion_tokens": 3]) == nil)
        #expect(Backend.cost(ofUsage: nil) == nil)
    }

    @Test func savedTurnKeepsItsCostAndOldOnesLoad() {
        let turn = SavedTurn(role: "assistant", text: "Done", timestamp: .now, cost: 0.0042)
        #expect(SavedTurn(from: turn.toDict())?.cost == 0.0042)
        let old = SavedTurn(from: ["role": "assistant", "text": "Done", "timestamp": 0.0])
        #expect(old?.text == "Done" && old?.cost == nil)
    }
}

/// Answers each call with the next completion; nil fails the call.
private final class ScriptedBackend: LLMBackend {
    let displayName = "Scripted", modelID = "scripted"
    let supportsTools = true, isAvailable = true
    private var calls: [LLMCompletion?]

    init(_ calls: [LLMCompletion?]) { self.calls = calls }

    func complete(systemPrompt: String, turns: [ConversationTurn], tools: [ToolDefinition]) async throws -> LLMCompletion {
        guard let next = calls.removeFirst() else { throw URLError(.networkConnectionLost) }
        return next
    }
}
