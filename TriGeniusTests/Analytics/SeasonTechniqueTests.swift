import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `SeasonTechnique`. Update alongside Analytics/SeasonTechnique.swift.

private let cal = Calendar.current
private let season = Season(year: 2026, today: cal.date(from: DateComponents(year: 2026, month: 12, day: 26))!)

private func workout(_ day: Int, provider: String = "garmin", minutes: Double, _ details: [String: Any]) -> SeasonWorkout {
    SeasonWorkout(start: cal.date(byAdding: .day, value: day, to: season.start)!,
                  family: SportFamily(sportKey: details["sport"] as! String), provider: provider, minutes: minutes,
                  detailsJSON: String(compactJSON: details), segmentsJSON: "", zoneHistogramData: Data(), hasEnteredTSS: false)
}

/// 10 km in `minutes` at 150 bpm; ground contact alternates by ±2 ms around `contact`.
private func run(_ day: Int, sport: String = "running", provider: String = "garmin", minutes: Double = 60,
                 contact: Int = 270, stride: Int = 100) -> SeasonWorkout {
    workout(day, provider: provider, minutes: minutes, [
        "sport": sport, "distance_km": 10, "avg_hr": 150,
        "running": ["avg_ground_contact_time_ms": contact + (day.isMultiple(of: 2) ? 2 : -2),
                    "avg_vertical_oscillation_cm": 8, "avg_stride_length_cm": stride],
    ])
}

private func swim(_ day: Int, swolf: Int, stroke: String = "freestyle", pool: Double = 25, lengths: Int = 20, counted: Int = 20) -> SeasonWorkout {
    workout(day, minutes: 40, ["sport": "lap_swimming", "swimming": ["pool_length_m": pool, "intervals": [
        ["stroke": stroke, "lengths": lengths, "garmin_lengths": counted, "swolf": swolf + (day.isMultiple(of: 2) ? 1 : -1)],
        ["is_rest": true, "stroke": "", "lengths": 0],
    ]]])
}

@Test func theFirstSixRunsAreComparedWithTheLastSix() throws {
    // Days 0–5 at 270 ms, 6–9 ignored, 100–105 at 260 ms.
    let runs = (0..<6).map { run($0) } + (6..<10).map { run($0, contact: 300) } + (100..<106).map { run($0, contact: 260) }
    let group = try #require(SeasonTechnique(runs, season: season).runs)
    #expect(group.sessions == 16)
    let contact = try #require(group.rows.first { $0.figure == .groundContact })
    #expect(contact.change.before == 270)
    #expect(contact.change.recent == 260)
    #expect(contact.isReal)
    #expect(contact.since == season.start)
    // 10 km in 60 min at 150 bpm: 10,000 m over 9,000 beats.
    let perBeat = try #require(group.rows.first { $0.figure == .metresPerBeat })
    #expect(abs(perBeat.change.recent - 10.0 / 9) < 1e-9)
    #expect(!perBeat.isReal)
    // 8 cm of a 100 cm stride.
    #expect(group.rows.first { $0.figure == .verticalRatio }?.change.before == 8)
}

@Test func aSmallChangeIsNoChange() throws {
    // 4 ms is more than the scatter explains, less than is worth stating.
    let runs = (0..<6).map { run($0) } + (100..<106).map { run($0, contact: 266) }
    let contact = try #require(SeasonTechnique(runs, season: season).runs?.rows.first { $0.figure == .groundContact })
    #expect(contact.change.isReal)
    #expect(!contact.isReal)
}

@Test func onlyRunsAtASimilarPaceAreCompared() throws {
    let steady = (0..<6).map { run($0) } + (100..<106).map { run($0) }
    // 10 km in 50 min, on a treadmill, or measured by another device: not comparable.
    let others = [run(20, minutes: 50), run(21, sport: "treadmill_running"), run(22, provider: "healthkit")]
    let group = try #require(SeasonTechnique(steady + others, season: season).runs)
    #expect(group.sessions == 12)
    #expect(abs(group.basis.lowerBound - 10 / 3.6 * 0.925) < 1e-9)
    // Inside the band, but 5 % faster at the end of the season.
    let faster = (0..<6).map { run($0) } + (100..<106).map { run($0, minutes: 60 / 1.05) }
    #expect(SeasonTechnique(faster, season: season).runs?.rows.isEmpty == true)
}

@Test func tooFewOrTooCloseRunsShowNothing() {
    let few = (0..<6).map { run($0) } + (100..<105).map { run($0) }
    #expect(SeasonTechnique(few, season: season).runs == .init(basis: 10 / 3.6 * 0.925...10 / 3.6 * 1.075, sessions: 11, rows: []))
    #expect(SeasonTechnique((0..<12).map { run($0) }, season: season).runs?.rows.isEmpty == true)
    #expect(SeasonTechnique([], season: season).runs == nil)
}

@Test func swolfComparesOneStrokeInOnePool() throws {
    let swims = (0..<6).map { swim($0, swolf: 50) } + (100..<106).map { swim($0, swolf: 44) }
        + [swim(20, swolf: 90, pool: 50), swim(21, swolf: 70, stroke: "breaststroke"),
           // Two lengths were merged into one, so its SWOLF is not that of a length.
           swim(22, swolf: 60, counted: 19), swim(23, swolf: 20, stroke: "drill")]
    let group = try #require(SeasonTechnique(swims, season: season).swims)
    #expect(group.basis == .init(stroke: "freestyle", poolMeters: 25))
    #expect(group.sessions == 12)
    #expect(group.rows.map(\.figure) == [.swolf])
    #expect(group.rows[0].change.before == 50)
    #expect(group.rows[0].change.recent == 44)
    #expect(group.rows[0].isReal)
}
