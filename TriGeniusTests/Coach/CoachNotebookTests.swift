import Foundation
import SwiftData
import Testing
@testable import TriGenius

// Pins what an edit by hand does to the coach's memory, and how a running chat hears of it.

@Test func replaceEntry_changesInPlaceAndNeverLosesTheNewText() {
    func replaced(_ list: [String], _ old: String?, _ new: String?) -> [String] {
        var list = list
        list.replaceEntry(old, with: new)
        return list
    }
    #expect(replaced(["a", "b", "c"], "b", "x") == ["a", "x", "c"])
    #expect(replaced(["a", "b"], nil, "x") == ["a", "b", "x"])
    #expect(replaced(["a", "b"], "a", nil) == ["b"])
    // The coach removed it while the athlete was typing.
    #expect(replaced(["a", "c"], "b", "x") == ["a", "c", "x"])
    #expect(replaced(["a", "c"], "b", nil) == ["a", "c"])
    // Changed into one that is there already.
    #expect(replaced(["a", "b", "c"], "c", "a") == ["b", "a"])
    #expect(replaced(["a"], "a", "a") == ["a"])
}

@Test func changeNote_namesOnlyWhatChanged() {
    #expect(CoachMemory.changeNote(from: ["a", "b"], to: ["b", "a"]) == nil)
    #expect(CoachMemory.changeNote(from: ["Kim", "PREFERENCES: [3f2a] hills"], to: ["Kim", "PREFERENCES: [aa01] track"])
        == "[Profile changed:\n- no longer true: PREFERENCES: [3f2a] hills\n- true now: PREFERENCES: [aa01] track]")
}

@Test func weekdayStored_readsTheCoachsWords() {
    #expect(WeekLayout.weekday(stored: "sunday") == 1)
    #expect(WeekLayout.weekday(stored: "Monday or Friday") == nil)
    #expect(WeekLayout.weekday(stored: nil) == nil)
}

@MainActor
struct CoachNotebookStoreTests {
    private let memory: CoachMemory

    init() throws {
        let configuration = ModelConfiguration(schema: TrainingDataStore.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        memory = CoachMemory(store: TrainingDataStore(container: try ModelContainer(for: TrainingDataStore.schema, configurations: configuration)))
    }

    @Test func aLimitMovesBetweenSportsAndKinds() {
        let shin = HardLimit(sport: .run, entry: .limitation(Limitation(item: "No ice", reason: nil)))
        memory.replaceLimit(nil, with: shin)
        let injury = HardLimit(sport: .run, entry: .injury(InjuryImpact(injury: "Shin", impact: "No intervals")))
        memory.replaceLimit(shin, with: injury)
        #expect(memory.hardLimits == [injury])
        let bike = HardLimit(sport: .bike, entry: injury.entry)
        memory.replaceLimit(injury, with: bike)
        #expect(memory.hardLimits == [bike])
        memory.replaceLimit(bike, with: nil)
        #expect(memory.hardLimits.isEmpty)
    }

    /// The id the coach's `remove_*` fields take is in the prompt for an entry written by hand.
    @Test func theCoachRemovesWhatTheAthleteWrote() async throws {
        memory.replaceLimit(nil, with: HardLimit(sport: .run, entry: .limitation(Limitation(item: "No ice", reason: "Fell"))))
        memory.updatePreferences { $0.trainingPreferences.replaceEntry(nil, with: "Hills") }
        let limit = try #require(memory.hardLimits.first?.entry.limitation?.refId)
        #expect(memory.facts.contains("HARD LIMITS: [\(limit)] running: No ice (Fell)"))
        #expect(memory.facts.contains("PREFERENCES: [\(MemoryRef.id("Hills"))] Hills"))
        let tools = ProfileToolHandler(memory: memory)
        _ = try await tools.execute(name: "update_sport_profile", arguments: ["sport": "running", "remove_limitation": limit])
        _ = try await tools.execute(name: "update_athlete_profile", arguments: ["remove_preference": MemoryRef.id("Hills")])
        #expect(memory.hardLimits.isEmpty)
        #expect(memory.preferences.trainingPreferences.isEmpty)
    }

    @Test func theCoachSavesTheWeekAndNotesAsTheNotebookDoes() async throws {
        let tools = ProfileToolHandler(memory: memory)
        var result = try await tools.execute(name: "update_athlete_profile", arguments: ["long_run_day": "sunday", "long_ride_day": "Saturday or Sunday"])
        #expect(memory.weeklyStructure.longRunDay == "Sunday")
        #expect(memory.weeklyStructure.longRideDay == nil)
        #expect(result.contains("long run → Sunday") && result.contains("long_ride_day: one of Sunday, Monday"))
        _ = try await tools.execute(name: "update_athlete_profile", arguments: ["long_run_day": "any"])
        #expect(memory.weeklyStructure.longRunDay == nil)

        _ = try await tools.execute(name: "update_sport_profile", arguments: ["sport": "running", "longest_effort": " 21 km\n", "notes": "Runs with a dog"])
        #expect(memory.facts.contains("SPORT NOTES: running: longest continuous: 21 km; notes: Runs with a dog"))
        result = try await tools.execute(name: "update_sport_profile", arguments: ["sport": "running", "longest_effort": "", "notes": " "])
        #expect(result.contains("longest effort: cleared") && result.contains("notes: cleared"))
        #expect(memory.sportProgress.progress(for: "running").maxContinuous == nil && memory.sportProgress.progress(for: "running").notes == nil)
        result = try await tools.execute(name: "update_sport_profile", arguments: ["sport": "strength", "longest_effort": "1 h"])
        #expect(result.contains("not for strength") && memory.sportProgress.progress(for: "strength").maxContinuous == nil)
    }

    @Test func feedbackIsChangedAndDeletedByItsRow() throws {
        memory.addFeedback("Legs heavy", category: "recovery")
        memory.addFeedback("Felt easy", category: "intensity")
        var heavy = try #require(memory.feedbackHistory.first)
        heavy.feedback = "Legs very heavy"
        memory.updateFeedback(id: heavy.id, to: heavy)
        #expect(memory.feedbackHistory.map(\.feedback) == ["Legs very heavy", "Felt easy"])
        memory.updateFeedback(id: heavy.id, to: nil)
        #expect(memory.feedbackHistory.map(\.feedback) == ["Felt easy"])
    }

    @Test func whatTheAthleteFillsInIsNoLongerMissing() {
        let before = memory.facts
        memory.updateProfile { $0.goals = ["Sub 3"] }
        let note = CoachMemory.changeNote(from: before, to: memory.facts)
        #expect(note?.contains("- no longer true: MISSING INFORMATION: training goals") == true)
        #expect(note?.contains("Goals: [\(MemoryRef.id("Sub 3"))] Sub 3") == true)
    }

    /// A limit deleted and entered again by hand, with a model switch in between: the new
    /// prompt holds it, and nothing in the history may call it void.
    @Test func aChangeNoteGoesWithThePromptItFollowed() async {
        let limit = HardLimit(sport: .run, entry: .limitation(Limitation(item: "No ice", reason: nil)))
        memory.replaceLimit(nil, with: limit)
        let brain = CoachBrain(memory: memory)
        brain.setBackends(chat: EchoBackend(), plan: nil)
        let earlier = brain.conversationHistory.count
        _ = await brain.sendMessage("Hi")
        memory.replaceLimit(limit, with: nil)
        _ = await brain.sendMessage("Plan my week")
        func sent() -> [String] {
            brain.conversationHistory.dropFirst(earlier).compactMap {
                if $0.role == .user, case .text(let text)? = $0.parts.first { text } else { nil }
            }
        }
        #expect(sent().last?.contains("no longer true: HARD LIMITS") == true)
        memory.replaceLimit(nil, with: limit)
        brain.setBackends(chat: EchoBackend(), plan: nil)
        #expect(sent() == ["Hi", "Plan my week"])
        _ = await brain.sendMessage("Go")
        #expect(sent() == ["Hi", "Plan my week", "Go"])
    }
}

private final class EchoBackend: LLMBackend {
    let displayName = "Echo", modelID = "echo"
    let supportsTools = false, isAvailable = true

    func complete(systemPrompt: String, turns: [ConversationTurn], tools: [ToolDefinition]) async throws -> LLMCompletion {
        LLMCompletion(text: "OK", toolCalls: [])
    }
}
