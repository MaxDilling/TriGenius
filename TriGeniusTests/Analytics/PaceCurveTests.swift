import Foundation
import Testing
@testable import TriGenius

// Pins `Analytics/PaceCurve.swift`: hand-computed windows over metres per second.
// Update alongside it.

private let gps: [Double?] = [48.1]

private func efforts(_ speed: [Double?], km: Double) -> PaceCurve.Efforts {
    PaceCurve.efforts(streams: [.speed: speed, .latitude: gps], distanceKm: km)
}

// MARK: The window

/// 200 s at 3 m/s, 100 s at 5 m/s, 200 s at 3 m/s: 400 m fit into the fast part.
@Test func theFastestStretchIsFound() {
    let steps = Array(repeating: 3.0, count: 200) + Array(repeating: 5.0, count: 100) + Array(repeating: 3.0, count: 200)
    #expect(PaceCurve.fastest(400, over: steps) == 80)
    // 500 m at 5 m/s take 100 s, the other 300 m 100 s at 3 m/s.
    #expect(PaceCurve.fastest(800, over: steps) == 200)
}

/// 10 m at 4 m/s: two and a half seconds.
@Test func theLastSecondCountsInPart() {
    #expect(PaceCurve.fastest(10, over: [4, 4, 4]) == 2.5)
}

/// 9 m end with the two full seconds of 4 and take 1 m of the 2 before them.
@Test func theFirstSecondCountsInPartToo() {
    #expect(PaceCurve.fastest(9, over: [1, 2, 4, 4]) == 2.5)
}

@Test func aRunShorterThanTheDistanceHasNoTime() {
    #expect(PaceCurve.fastest(13, over: [4, 4, 4]) == nil)
}

/// The clock runs on through a standstill: 20 m are 5 + 10 + 0 s.
@Test func aStopCountsAsTime() {
    let steps = [4.0, 4] + Array(repeating: 0.0, count: 10) + [4.0, 4, 4]
    #expect(PaceCurve.fastest(20, over: steps) == 15)
}

// MARK: Holes

/// In a per-second recording two seconds are a dropout, three a pause.
@Test func onlyADropoutIsReadAcross() {
    let steady = [Double?](repeating: 3, count: 40)
    #expect(PaceCurve.metersPerSecond(steady + [nil, nil] + steady).reduce(0, +) == 246)
    #expect(PaceCurve.metersPerSecond(steady + [nil, nil, nil] + steady).reduce(0, +) == 240)
}

/// A reading every five seconds: the speed holds until the next one, a minute's hole
/// stays a pause.
@Test func aSparseRecordingHoldsItsSpeed() {
    let sparse = (0..<10).flatMap { _ in [3.0, nil, nil, nil, nil] as [Double?] }
    #expect(PaceCurve.metersPerSecond(sparse + [3]).reduce(0, +) == 153)
    // 46 s up to the tenth reading and the last one; the 64 s between them are a pause.
    #expect(PaceCurve.metersPerSecond(sparse + Array(repeating: nil, count: 60) + [3]).reduce(0, +) == 141)
}

/// 30 m/s is a GPS jump: the second is a dropout like any other.
@Test func aGPSJumpIsNoReading() {
    #expect(PaceCurve.metersPerSecond([3, 3, 30, 3]) == [3, 3, 3, 3])
}

// MARK: One run

/// 1200 m at 4 m/s: 400, 800 and 1000 m, not the mile.
@Test func aRunHasTimesAsFarAsItWent() {
    #expect(efforts(Array(repeating: 4, count: 300), km: 1.2) == PaceCurve.Efforts(seconds: [100, 200, 250]))
}

/// 1012 m of speed, but 995 m recorded: no 1 km.
@Test func theRecordedDistanceIsTheLimit() {
    #expect(efforts(Array(repeating: 4, count: 253), km: 0.995) == PaceCurve.Efforts(seconds: [100, 200]))
}

/// 1200 m of speed against 1.18 km recorded (1.7 % off) and 1.17 km (2.6 %).
@Test func aRunOffItsDistanceIsLeftOut() {
    let speed = [Double?](repeating: 4, count: 300)
    #expect(efforts(speed, km: 1.18).leftOut == nil)
    #expect(efforts(speed, km: 1.17) == PaceCurve.Efforts(leftOut: .implausible))
}

@Test func aRunWithoutGPSIsLeftOut() {
    let streams: [WorkoutStreams.Metric: [Double?]] = [.speed: Array(repeating: 4, count: 300)]
    #expect(PaceCurve.efforts(streams: streams, distanceKm: 1.2) == PaceCurve.Efforts(leftOut: .unrecorded))
}

/// 400 m in 40 s at 10 m/s: a car.
@Test func aRecordingFasterThanTheWorldRecordIsLeftOut() {
    #expect(efforts(Array(repeating: 10, count: 100), km: 1) == PaceCurve.Efforts(leftOut: .implausible))
}

// MARK: The range

@Test func theFastestRunSetsEachDistance() {
    let day1 = Date(timeIntervalSince1970: 0), day2 = Date(timeIntervalSince1970: 86_400)
    let curve = PaceCurve.aggregate([
        ("a", "Run A", day1, [PaceCurve.Efforts(seconds: [90, 190, 240])]),
        ("b", "Run B", day2, [PaceCurve.Efforts(seconds: [80, 200])]),
        ("c", "Treadmill", day2, [PaceCurve.Efforts(leftOut: .unrecorded)]),
    ])
    #expect(curve == PaceCurve.Curve(points: [
        PaceCurve.Point(meters: 400, seconds: 80, activityId: "b", activityName: "Run B", date: day2),
        PaceCurve.Point(meters: 800, seconds: 190, activityId: "a", activityName: "Run A", date: day1),
        PaceCurve.Point(meters: 1000, seconds: 240, activityId: "a", activityName: "Run A", date: day1),
    ], leftOut: [.unrecorded: 1]))
    #expect(curve.points[0].secondsPerKm == 200)
}

@Test func distanceLabels() {
    #expect(PaceCurve.distances.map(PaceCurve.distanceLabel) == [
        "400 m", "800 m", "1 km", "1 mile", "3 km", "5 km", "10 km", "15 km", "Half marathon", "30 km", "Marathon",
    ])
}
