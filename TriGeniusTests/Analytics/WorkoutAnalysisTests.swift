import Testing
@testable import TriGenius

// Pins the splits, halves and drift of one session against hand-built streams.

/// Constant within each half: `seconds` bins, the first half at `a`, the second at `b`.
private func halves(_ a: Double, _ b: Double, seconds: Int) -> [Double?] {
    (0..<seconds).map { $0 < seconds / 2 ? a : b }
}

/// The distance after each second at the given speeds.
private func distance(_ speeds: [Double?]) -> [Double?] {
    var meters = 0.0
    return speeds.map { speed in defer { meters += speed! }; return meters }
}

@Test func runSplitsComeFromTheRecordedDistance() {
    // 4 m/s for 600 s, then 5 m/s for 600 s; the third kilometre is 400 m of the one and
    // 600 m of the other.
    let analysis = WorkoutAnalysis([.distance: distance(halves(4, 5, seconds: 1201))], family: .run)
    #expect(analysis.splits.map { $0.seconds.rounded() } == [250, 250, 220, 200, 200, 80])
    #expect(analysis.splits.map { $0.meters!.rounded() } == [1000, 1000, 1000, 1000, 1000, 400])
    #expect(analysis.splits.last?.endMeters == 5400)
}

@Test func everyKilometreOfALongRunWhereTheCoachGetsCoarserSplits() {
    // 24.05 km at 4 m/s: over 22 km the coach's splits are 2 km long.
    let run = WorkoutAnalysis([.distance: distance(Array(repeating: 4, count: 6013))], family: .run)
    #expect(run.splits.count == 12)
    let kilometres = run.splits(everyMeters: 1000)
    #expect(kilometres.count == 24)
    #expect(kilometres.allSatisfy { $0.meters!.rounded() == 1000 && $0.seconds.rounded() == 250 })
    // 48 m are left, too few for a pace of their own; from 100 m on they are a part.
    #expect(kilometres.last?.endMeters?.rounded() == 24000)
    let longer = WorkoutAnalysis([.distance: distance(Array(repeating: 4, count: 6101))], family: .run)
    #expect(longer.splits(everyMeters: 1000).last?.meters?.rounded() == 400)
    #expect(WorkoutAnalysis([.speed: halves(4, 4, seconds: 600)], family: .run).splits(everyMeters: 1000).isEmpty)
}

@Test func aPauseTakesNoTime() {
    // 1000 m in 250 s, 120 s without any reading, 1000 m in 250 s.
    let first = (0...250).map { Double($0) * 4 as Double? }
    let second = (0...250).map { 1000 + Double($0) * 4 as Double? }
    let analysis = WorkoutAnalysis([.distance: first + Array(repeating: nil, count: 120) + second], family: .run)
    #expect(analysis.splits.count == 2)
    #expect(abs(analysis.splits[0].seconds - 250) <= 1)
    #expect(abs(analysis.splits[1].seconds - 250) <= 2)
}

@Test func driftIsWhatAHeartbeatLosesInTheSecondHalf() {
    // 200 W at 140 bpm, then 200 W at 150 bpm: 1 − 140 / 150.
    let ride: WorkoutAnalysis.Streams = [.power: halves(200, 200, seconds: 2400), .heartRate: halves(140, 150, seconds: 2400)]
    let analysis = WorkoutAnalysis(ride, family: .bike)
    #expect(abs(analysis.driftPercent! - 100.0 * 10 / 150) < 1e-9)
    #expect(analysis.halves.map(\.heartRate) == [140, 150])
    #expect(analysis.splits.map(\.end) == [300, 600, 900, 1200, 1500, 1800, 2100, 2400])
}

@Test func noDriftForAShortSessionOrWithoutHeartRate() {
    #expect(WorkoutAnalysis([.power: halves(200, 200, seconds: 600), .heartRate: halves(140, 150, seconds: 600)],
                            family: .bike).driftPercent == nil)
    #expect(WorkoutAnalysis([.power: halves(200, 200, seconds: 2400)], family: .bike).driftPercent == nil)
}

@Test func formCountsOnlyWhileRunning() {
    // The second half stands still: cadence 0, no form.
    let analysis = WorkoutAnalysis([
        .cadence: halves(170, 0, seconds: 120), .strideLength: halves(100, 0, seconds: 120),
        .verticalOscillation: halves(8, 0, seconds: 120), .elevation: halves(500, 512, seconds: 120),
    ], family: .run)
    #expect(analysis.halves[0].cadence == 170)
    #expect(analysis.halves[0].verticalRatio == 8)
    #expect(analysis.halves[1].cadence == nil)
    #expect(analysis.halves[1].verticalRatio == nil)
    #expect(analysis.halves[1].netElevation == 0)
}

@Test func anEmptyRecordingHasNoParts() {
    let analysis = WorkoutAnalysis([:], family: .run)
    #expect(analysis.halves.isEmpty && analysis.splits.isEmpty && analysis.driftPercent == nil)
}
