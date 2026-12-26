import Foundation
import SwiftData
import Testing
@testable import TriGenius

@MainActor
@Suite struct LongTermCoachTests {
    private let memory: CoachMemory
    private static let tool = LongTermCoachToolHandler.toolName
    private static let facts = ["question": "How do I build up?", "goal": "Marathon, 20 weeks left", "current_form": "CTL 50",
                                "recent_training": "6 h a week", "background": "unknown"]

    init() throws {
        let configuration = ModelConfiguration(schema: TrainingDataStore.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        memory = CoachMemory(store: TrainingDataStore(container: try ModelContainer(for: TrainingDataStore.schema, configurations: configuration)))
    }

    private func brain(chat: [LLMCompletion?] = [], plan: RecordingBackend?) -> CoachBrain {
        let brain = CoachBrain(memory: memory)
        brain.setBackends(chat: RecordingBackend(chat), plan: plan)
        brain.setPlanning(false)
        return brain
    }

    private func calls(_ count: Int, _ arguments: [String: Any] = facts) -> LLMCompletion {
        LLMCompletion(text: nil, toolCalls: Array(repeating: ToolCallRecord(name: Self.tool, arguments: arguments), count: count), cost: 0.25)
    }

    private func results(_ brain: CoachBrain) -> [String] {
        brain.conversationHistory.flatMap(\.parts).compactMap { if case .toolResult(let r) = $0 { r.result } else { nil } }
    }

    private let done = LLMCompletion(text: "Done", toolCalls: [])
    private func answer(_ text: String?) -> LLMCompletion { LLMCompletion(text: text, toolCalls: [], cost: 0.5) }

    @Test func oneQuestionPerReply() async {
        let mentor = RecordingBackend([answer("Build slowly"), answer("Hold")])
        let brain = brain(chat: [calls(2), calls(1), done, calls(1), done], plan: mentor)
        _ = await brain.sendMessage("Season?")
        #expect(mentor.messages.count == 1)
        #expect(results(brain).filter { $0.contains("Build slowly") }.count == 1)
        #expect(results(brain).filter { $0.contains("one question per reply") }.count == 2)
        #expect(brain.lastReplyAdvice?.answer == "Build slowly")
        #expect(brain.lastReplyCost == 1)
        _ = await brain.sendMessage("And after that?")
        #expect(mentor.messages.count == 2)
        #expect(brain.lastReplyAdvice?.answer == "Hold")
    }

    @Test func aFailureLeavesNoTraceOfHavingAsked() async {
        for reply in [nil, answer(nil)] {
            let mentor = RecordingBackend([reply])
            let brain = brain(chat: [calls(1), calls(1), done], plan: mentor)
            #expect(await brain.sendMessage("Season?") == "Done")
            #expect(results(brain).first?.contains("do NOT say") == true)
            #expect(mentor.messages.count == 1)
            #expect(brain.lastReplyAdvice == nil)
        }
    }

    /// Neither costs the reply its question.
    @Test func incompleteOrLongQuestionsAreNotSent() async {
        let mentor = RecordingBackend([answer("Build slowly")])
        let long = Self.facts.merging(["background": String(repeating: "x", count: 4000)]) { $1 }
        let brain = brain(chat: [calls(1, ["question": "Season?"]), calls(1, long), calls(1), done], plan: mentor)
        _ = await brain.sendMessage("Season?")
        #expect(results(brain).first?.contains("goal, current_form, recent_training, background missing") == true)
        #expect(mentor.messages.count == 1)
        #expect(brain.lastReplyAdvice != nil)
    }

    @Test func existsOnlyBesideAPlanModelTheChatIsNotUsing() {
        func offered(_ brain: CoachBrain) -> [Bool] {
            [brain.availableTools.contains { $0.name == Self.tool }, brain.debugSystemPrompt.contains(Self.tool)]
        }
        #expect(offered(brain(plan: nil)) == [false, false])
        let brain = brain(plan: RecordingBackend([]))
        #expect(offered(brain) == [true, true])
        brain.setPlanning(true)
        #expect(offered(brain) == [false, false])
        brain.setPlanning(false)
        #expect(offered(brain) == [true, true])
        #expect(!brain.debugSystemPrompt.contains("{long_term"))
    }

    /// The coach passes none of them.
    @Test func hardLimitsAlwaysGoAlong() async throws {
        memory.replaceLimit(nil, with: HardLimit(sport: .run, entry: .limitation(Limitation(item: "No runs over 10 km", reason: "Knee"))))
        memory.replaceLimit(nil, with: HardLimit(sport: .bike, entry: .injury(InjuryImpact(injury: "Neck", impact: "No aero position"))))
        memory.updateSportProgress(sport: "strength") { $0.excludedAreas = [StrengthProfile.Area.allCases[0].rawValue] }
        let mentor = RecordingBackend([answer("OK")])
        let brain = brain(chat: [calls(1), done], plan: mentor)
        _ = await brain.sendMessage("My secret chat message")
        let request = try #require(mentor.messages.first)
        #expect(request.contains("- cycling injury: Neck — No aero position\n- running: No runs over 10 km (Knee)\n- strength: works around"))
        #expect(request.contains("QUESTION: How do I build up?") && request.contains("GOAL: Marathon, 20 weeks left"))
        #expect(!request.contains("secret"))
        #expect(mentor.prompts == [LongTermCoachToolHandler.systemPrompt])
    }

    @Test func savedTurnKeepsTheAdviceAndOldOnesLoad() {
        let advice = LongTermAdvice(question: "Q", facts: "F", answer: "A", model: "m")
        #expect(SavedTurn(from: SavedTurn(role: "assistant", text: "Done", timestamp: .now, advice: advice).toDict())?.advice == advice)
        let old = SavedTurn(from: ["role": "assistant", "text": "Done", "timestamp": 0.0])
        #expect(old?.text == "Done" && old?.advice == nil)
    }
}

/// Answers each call with the next completion, nil fails it; keeps what it was sent.
private final class RecordingBackend: LLMBackend {
    let displayName = "Recording", modelID = "recording"
    let supportsTools = true, isAvailable = true
    private var replies: [LLMCompletion?]
    private(set) var messages: [String] = []
    private(set) var prompts: [String] = []

    init(_ replies: [LLMCompletion?]) { self.replies = replies }

    func complete(systemPrompt: String, turns: [ConversationTurn], tools: [ToolDefinition]) async throws -> LLMCompletion {
        prompts.append(systemPrompt)
        if case .text(let text)? = turns.last?.parts.first { messages.append(text) }
        guard let next = replies.removeFirst() else { throw URLError(.timedOut) }
        return next
    }
}
