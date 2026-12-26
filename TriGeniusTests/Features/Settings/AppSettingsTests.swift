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
