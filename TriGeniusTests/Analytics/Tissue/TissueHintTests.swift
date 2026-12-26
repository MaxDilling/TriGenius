import Testing
import Foundation
@testable import TriGenius

// Pins when the tissue state speaks unasked, and how: a hard session of today or tomorrow
// on a group at Loaded or above that morning.

private let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return c
}()

private let monday = cal.date(from: DateComponents(year: 2026, month: 9, day: 21))!

private func forecast(_ group: TissueGroup, _ muscle: [Int], tendon: [Int]? = nil) -> TissueForecast {
    TissueForecast(group: group, days: muscle.indices.map { index in
        TissueDayState(date: cal.date(byAdding: .day, value: index, to: monday)!, muscle: LoadLevel(rawValue: muscle[index])!,
                       tendon: tendon.map { LoadLevel(rawValue: $0[index])! })
    })
}

private func run(_ id: String, in days: Int) -> PlannedSession {
    PlannedSession(id: UUID(), date: cal.date(byAdding: .day, value: days, to: monday)!, sport: .run, title: "Threshold",
                   isKey: false, loads: [.calves], durationMinutes: 60, dose: TissueSession.endurance(.run, tl: 80), recordId: id)
}

private func hint(_ forecasts: [TissueForecast], _ planned: [PlannedSession], hard: Set<String> = ["a", "b"],
                  sessions: Int = 100) -> TissueHint? {
    TissueHint.make(.init(forecasts: forecasts, conflicts: [], planned: planned, nextKeySession: nil, previouslyListed: [],
                          period: nil, sessionCount: sessions, today: monday),
                    hard: hard, calendar: cal)
}

@Test func tissueHint_namesTheGroupAndTheSession() {
    let calves = forecast(.calves, [3, 3, 2, 1], tendon: [4, 3, 3, 1])
    let tomorrow = hint([calves], [run("a", in: 1)])
    #expect(tomorrow?.message == "Calves (Achilles) still loaded tomorrow, by the app's estimate. Threshold can wait or be easier.")
    #expect(tomorrow?.followUpPrompt == "The app estimates my calves (Achilles) as still loaded tomorrow. Suggest an easier version of Threshold or a better day for it. Change nothing before I agree.")
    #expect(tomorrow?.key == "a|calves")
    #expect(hint([forecast(.quads, [4, 3, 3, 2])], [run("a", in: 0)])?.message
        == "Quads still loaded today, by the app's estimate. Threshold can wait or be easier.")
}

@Test func tissueHint_isSilentWhenNothingWouldChange() {
    let loaded = forecast(.calves, [3, 3, 3, 1])
    // Moderate is any morning after training.
    #expect(hint([forecast(.calves, [2, 2, 2, 1])], [run("a", in: 1)]) == nil)
    // Loaded today, clear when the session comes.
    #expect(hint([forecast(.calves, [3, 1, 1, 1])], [run("a", in: 1)]) == nil)
    #expect(hint([loaded], [run("a", in: 1)], hard: []) == nil)
    #expect(hint([loaded], [run("a", in: 2)]) == nil)
    #expect(hint([loaded], [run("a", in: 1)], sessions: 19) == nil)
    // A run takes a quarter of its largest dose on the shins: not what it rests on.
    #expect(hint([forecast(.shins, [4, 4, 4, 4])], [run("a", in: 1)]) == nil)
}

@Test func tissueHint_saysOneThing() {
    let calves = forecast(.calves, [3, 3, 1, 1]), quads = forecast(.quads, [4, 3, 1, 1])
    // Of two loaded groups the heavier one, then in anatomical order; of two sessions the first.
    #expect(hint([calves, quads], [run("b", in: 1), run("a", in: 0)])?.key == "a|quads")
    #expect(hint([calves, quads], [run("a", in: 1)])?.key == "a|calves")
}
