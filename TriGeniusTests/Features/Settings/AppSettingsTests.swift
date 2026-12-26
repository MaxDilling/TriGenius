import Foundation
import Testing
@testable import TriGenius

@Test @MainActor func gamificationIsOnUntilTheAthleteSwitchesItOff() throws {
    let name = "AppSettingsTests"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.removePersistentDomain(forName: name)
    #expect(AppSettings.storedGamification(in: defaults))
    defaults.set(false, forKey: AppSettings.gamificationKey)
    #expect(!AppSettings.storedGamification(in: defaults))
    defaults.set(true, forKey: AppSettings.gamificationKey)
    #expect(AppSettings.storedGamification(in: defaults))
}

@Test @MainActor func nothingIsSentToOpenRouterWithoutConsent() async {
    let stored = UserDefaults.standard.object(forKey: AppSettings.cloudAIConsentKey)
    defer { UserDefaults.standard.set(stored, forKey: AppSettings.cloudAIConsentKey) }
    UserDefaults.standard.removeObject(forKey: AppSettings.cloudAIConsentKey)
    let backend = AppSettings.openRouterBackend(model: "openrouter/auto", reasoningEffort: nil)
    #expect(!backend.isAvailable)
    await #expect(throws: CoachBrainError.noConsent) {
        try await backend.complete(systemPrompt: "", turns: [.user("Hi")], tools: [])
    }
}
