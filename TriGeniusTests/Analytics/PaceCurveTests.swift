import Foundation
import Testing
@testable import TriGenius

// Pins `Analytics/PaceCurve.swift`: hand-computed windows over cumulative distance.
// Update alongside it.

/// Readings from stretches of (seconds, m/s), one a second.
private func run(_ stretches: (seconds: Int, speed: Double)...) -> [PaceCurve.Reading] {
    var readings: [PaceCurve.Reading] = [(0, 0)]
    for stretch in stretches {
        for _ in 0..<stretch.seconds {
            let last = readings[readings.count - 1]
            readings.append((last.seconds + 1, last.meters + stretch.speed))
        }
    }
    return readings
}

private func best(_ times: (Double, Double)...) -> PaceCurve.Efforts {
    PaceCurve.Efforts(best: times.map { .init(meters: $0.0, seconds: $0.1) })
}

// MARK: The window

/// 200 s at 3 m/s, 100 s at 5 m/s, 200 s at 3 m/s: 400 m fit into the fast part.
@Test func theFastestStretchIsFound() {
    let readings = run((200, 3), (100, 5), (200, 3))
    #expect(PaceCurve.fastest(400, over: readings) == 80)
    // 500 m at 5 m/s take 100 s, the other 300 m 100 s at 3 m/s.
    #expect(PaceCurve.fastest(800, over: readings) == 200)
}

/// 10 m at 4 m/s: two and a half seconds.
@Test func theLastSecondCountsInPart() {
    #expect(PaceCurve.fastest(10, over: run((3, 4))) == 2.5)
}

/// 9 m end with the two full seconds of 4 and take 1 m of the 2 before them.
@Test func theFirstSecondCountsInPartToo() {
    #expect(PaceCurve.fastest(9, over: run((1, 1), (1, 2), (2, 4))) == 2.5)
}

@Test func aRunShorterThanTheDistanceHasNoTime() {
    #expect(PaceCurve.fastest(13, over: run((3, 4))) == nil)
}

/// The clock runs on through a standstill: 20 m are 2 + 10 + 3 s, whether the watch
/// recorded the stop or paused.
@Test func aStopCountsAsTime() {
    #expect(PaceCurve.fastest(20, over: run((2, 4), (10, 0), (3, 4))) == 15)
    #expect(PaceCurve.fastest(20, over: [(0, 0), (2, 8), (12, 8), (15, 20)]) == 15)
}

/// 10 km at 3.35 m/s, a stop of 15 s, then 830 m: the stop lies behind the distance.
@Test func aStopRightAfterTheDistanceStaysOutside() throws {
    let time = try #require(PaceCurve.fastest(10_000, over: run((2990, 3.35), (15, 0), (248, 3.35))))
    #expect(abs(time - 10_000 / 3.35) < 0.001)
}

// MARK: One run

/// 1200 m at 4 m/s: up to 1 km, not 1500 m.
@Test func aRunHasTimesAsFarAsItWent() {
    #expect(PaceCurve.efforts(run((300, 4)), hasTrack: true) == best((400, 100), (800, 200), (1000, 250)))
}

/// A reading that falls back or repeats its second is dropped: still 4 m/s.
@Test func onlyAdvancingReadingsCount() {
    let readings: [PaceCurve.Reading] = [(0, 0), (50, 200), (50, 210), (60, 190), (125, 500)]
    #expect(PaceCurve.efforts(readings, hasTrack: true) == best((400, 100)))
}

@Test func aRunWithoutTrackOrDistanceIsLeftOut() {
    #expect(PaceCurve.efforts(run((300, 4)), hasTrack: false) == PaceCurve.Efforts(leftOut: .unrecorded))
    #expect(PaceCurve.efforts([], hasTrack: true) == PaceCurve.Efforts(leftOut: .unrecorded))
}

/// 400 m in 40 s is a car, 100 m in one second a GPS jump.
@Test func aRecordingFasterThanAWorldRecordIsLeftOut() {
    #expect(PaceCurve.efforts(run((100, 10)), hasTrack: true) == PaceCurve.Efforts(leftOut: .implausible))
    #expect(PaceCurve.efforts(run((200, 3), (1, 100), (200, 3)), hasTrack: true) == PaceCurve.Efforts(leftOut: .implausible))
}

// MARK: Grade-adjusted

/// 1200 m at 4 m/s with a constant grade: every metre counts as `gradeFactor` metres.
@Test(arguments: [0, 0.1, -0.1]) func aSlopeCountsAsItsFlatMetres(grade: Double) throws {
    let meters = (0...300).map { Double($0) * 4 }
    let efforts = PaceCurve.gradeAdjustedEfforts([.distance: meters, .elevation: meters.map { 100 + $0 * grade }])
    let factor = GradeAdjustedPace.gradeFactor(grade)
    let km = try #require(efforts.best.first { $0.meters == 400 })
    #expect(abs(km.seconds - 100 / factor) < 0.06)
    #expect(efforts.best.contains { $0.meters == 1500 } == (1200 * factor >= 1500))
}

/// Seconds without a reading: the distance runs on between its neighbours, the altitude stays.
@Test func gapsInTheStreamsAreBridged() {
    var meters: [Double?] = (0...300).map { Double($0) * 4 }, elevation: [Double?] = meters.map { _ in 80 }
    for second in [0, 7, 8, 150] { elevation[second] = nil }
    meters[20] = nil
    #expect(PaceCurve.gradeAdjustedEfforts([.distance: meters, .elevation: elevation]) == best((400, 100), (800, 200), (1000, 250)))
}

@Test func aRunWithoutElevationIsNotAdjusted() {
    let meters: [Double?] = (0...300).map { Double($0) * 4 }
    #expect(PaceCurve.gradeAdjustedEfforts([.distance: meters]) == PaceCurve.Efforts(leftOut: .noElevation))
    #expect(PaceCurve.gradeAdjustedEfforts([.distance: meters, .elevation: [nil, nil]]) == PaceCurve.Efforts(leftOut: .noElevation))
    #expect(PaceCurve.gradeAdjustedEfforts([.elevation: [80, 80]]) == PaceCurve.Efforts(leftOut: .unrecorded))
}

// MARK: Codec

@Test func paceCurveRoundTrips() {
    let efforts = best((400, 95.2), (1609.344, 401))
    #expect(PaceCurve.encode(efforts) == #"{"best":[{"m":400,"s":95.2},{"m":1609.344,"s":401}]}"#)
    #expect(PaceCurve.decode(PaceCurve.encode(efforts)) == efforts)
    #expect(PaceCurve.encode(.init(leftOut: .unrecorded)) == #"{"best":[],"left_out":"unrecorded"}"#)
    #expect(PaceCurve.decode("") == nil)
}

/// A duathlon's two runs are one curve; a leg without times does not hide the other's.
@Test func runLegsMergeToTheFastest() {
    let first = best((400, 90), (800, 200)), second = best((400, 95), (800, 190), (1000, 240))
    #expect(PaceCurve.decode(PaceCurve.encode(legs: [first, second])) == best((400, 90), (800, 190), (1000, 240)))
    #expect(PaceCurve.decode(PaceCurve.encode(legs: [.init(leftOut: .unrecorded), first])) == first)
    #expect(PaceCurve.encode(legs: []) == "")
}

// MARK: The range

@Test func theFastestRunSetsEachDistance() {
    let day1 = Date(timeIntervalSince1970: 0), day2 = Date(timeIntervalSince1970: 86_400)
    func run(_ id: String, _ date: Date, _ efforts: PaceCurve.Efforts?, source: DataSource? = .garmin) -> PaceCurve.Run {
        .init(id: id, name: "Run \(id)", date: date, source: source, efforts: efforts)
    }
    let curve = PaceCurve.aggregate([
        run("a", day1, best((400, 90), (800, 190), (1000, 240), (1500, 380))),
        run("b", day2, best((400, 80), (800, 200))),
        run("treadmill", day2, .init(leftOut: .unrecorded)),
        run("old", day1, nil),
        run("sourceless", day1, nil, source: nil),
    ])
    // 1500 m are stored but not shown.
    #expect(curve == PaceCurve.Curve(points: [
        PaceCurve.Point(meters: 400, seconds: 80, activityId: "b", activityName: "Run b", date: day2),
        PaceCurve.Point(meters: 800, seconds: 190, activityId: "a", activityName: "Run a", date: day1),
        PaceCurve.Point(meters: 1000, seconds: 240, activityId: "a", activityName: "Run a", date: day1),
    ], leftOut: [.unrecorded: 2], notLoaded: [.garmin: 1]))
    #expect(curve.points[0].secondsPerKm == 200)
}

@Test func distanceLabels() {
    #expect(PaceCurve.shown.isSubset(of: PaceCurve.distances))
    #expect(PaceCurve.shown.sorted().map(PaceCurve.distanceLabel) == [
        "400 m", "800 m", "1 km", "1 mile", "2 km", "3 km", "5 km", "10 km", "15 km", "Half marathon", "30 km", "Marathon",
    ])
}
