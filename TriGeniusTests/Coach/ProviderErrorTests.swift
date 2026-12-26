import Foundation
import Testing
@testable import TriGenius

/// A provider that fails after OpenRouter has already answered with status 200.
@MainActor
@Suite(.serialized) struct ProviderErrorTests {
    private let backend = OpenAICompatibleBackend(displayName: "OpenRouter", baseURL: StubServer.baseURL, model: "m")

    @Test func anErrorInTheStreamFailsTheReplyAndKeepsItsCost() async {
        StubServer.start(answering: """
        data: {"choices":[{"index":0,"delta":{"content":"Ride easy, and"}}]}

        data: {"error":{"code":502,"message":"Provider disconnected"},"choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}],"usage":{"cost":0.25}}


        """)
        let brain = CoachBrain(memory: CoachMemory())
        brain.setBackends(chat: backend, plan: nil)
        #expect(await brain.sendMessage("Hi") == "Error: OpenRouter error 502: Provider disconnected")
        #expect(brain.lastReplyCost == 0.25)
    }

    @Test func aCutOffAnswerIsAnError() async {
        StubServer.start(answering: #"{"choices":[{"message":{"content":"Ride"},"finish_reason":"error","error":{"code":502,"message":"Provider disconnected"}}]}"#)
        await #expect(throws: OpenAICompatibleError.self) {
            try await backend.complete(systemPrompt: "", turns: [.user("Hi")], tools: [])
        }
    }
}
