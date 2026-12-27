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

/// This Week stands where the first of the two cards it replaced was, once.
@Test @MainActor func aLayoutOfAnOlderVersionGetsOneWeekCard() {
    func layout(_ sections: String?, pinned: String?, gamification: Bool = true) -> [String] {
        AppSettings.dashboardLayout(sections: sections, pinned: pinned, gamification: gamification)
            .map { ($0.isVisible ? "" : "-") + "\($0.section)" }.filter { !["trends", "-tissueLoad", "-aiInsight"].contains($0) }
    }
    let rest = ",trends,-tissue_load,-ai_insight"
    #expect(layout(nil, pinned: nil) == ["upNext", "thisWeek", "pinned"])
    // Both: the streak first, then the pinned card first.
    #expect(layout("up_next,streak,pinned" + rest, pinned: "ctl,weekly_target") == ["upNext", "thisWeek", "pinned"])
    #expect(layout("up_next,pinned,streak" + rest, pinned: "weekly_target,ctl") == ["upNext", "thisWeek", "pinned"])
    #expect(layout("up_next,pinned,streak" + rest, pinned: "ctl,weekly_target") == ["upNext", "pinned", "thisWeek"])
    // Only the pinned card: the streak taken off, off with gamification, or not known yet.
    #expect(layout("-streak,up_next,pinned" + rest, pinned: "ctl,weekly_target") == ["upNext", "pinned", "thisWeek"])
    #expect(layout("streak,up_next,pinned" + rest, pinned: "weekly_target", gamification: false) == ["upNext", "thisWeek", "pinned"])
    #expect(layout("pinned,up_next" + rest, pinned: "weekly_target") == ["thisWeek", "pinned", "upNext"])
    // Pins never changed held the weekly target last.
    #expect(layout("pinned,-streak,up_next" + rest, pinned: nil) == ["pinned", "thisWeek", "upNext"])
    // Only the streak, or neither.
    #expect(layout("up_next,streak,pinned" + rest, pinned: "ctl") == ["upNext", "thisWeek", "pinned"])
    #expect(layout("up_next,-streak,pinned" + rest, pinned: "ctl") == ["upNext", "-thisWeek", "pinned"])
    #expect(layout("up_next,-streak,-pinned" + rest, pinned: "weekly_target") == ["upNext", "-thisWeek", "-pinned"])
}

/// Off, Tissue Load has no place in the app, but a tab bar that holds it stays valid.
@Test @MainActor func tissueLoadIsOffByDefault() {
    #expect(UserDefaults(suiteName: "net.Narica.TriGenius.tests.unset")?.bool(forKey: TissueLoad.shownKey) == false)
    #expect(AppArea.tabBar(stored: "dashboard,coach,tissue_load,calendar") == [.dashboard, .coach, .tissueLoad, .calendar])
    #expect(AppArea.wideTabs.contains(.tissueLoad) == TissueLoad.isShown)
    #expect(AppArea.moreGroups.contains { $0.areas.contains(.tissueLoad) } == TissueLoad.isShown)
    #expect(DashboardSection.tissueLoad.isOffered == TissueLoad.isShown)
    #expect(TrainingLoadToolHandler().definitions.contains { $0.name == "get_tissue_load" } == TissueLoad.isShown)
    #expect((TissueCardModel.Input.live(atpPlan: nil) != nil) == TissueLoad.isShown)
}
