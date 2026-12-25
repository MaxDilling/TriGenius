import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for the sets per muscle. Update alongside Analytics/MuscleVolume.swift.

private let cal = Calendar.current
private let monday = TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000))
private let today = day(3)
private func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: monday)! }

private func sets(_ id: String, _ count: Int, kg: Double? = nil) -> [StrengthSets.SetRow] {
    Array(repeating: .init(exerciseId: id, reps: 8, weightKg: kg), count: count)
}

private func volume(_ sessions: [(Int, [StrengthSets.SetRow])]) -> MuscleVolume? {
    MuscleVolume(sessions: sessions.map { (day($0.0), $0.1) }, today: today)
}

private func row(_ muscle: GarminMuscle, _ volume: MuscleVolume) -> MuscleVolume.Row? {
    volume.rows.first { $0.muscle == muscle }
}

@Test func primaryCountsWholeSecondaryHalf() throws {
    // Bench press: chest; shoulders and triceps assist. 4 sets.
    let v = try #require(volume([(0, sets("bench_press", 4))]))
    #expect(row(.chest, v)?.sets == 4)
    #expect(row(.shoulders, v)?.sets == 2)
    #expect(row(.triceps, v)?.sets == 2)
    #expect(row(.quads, v)?.sets == 0)
    #expect(v.rows.count == 17)
    #expect(v.rows.first?.muscle == .chest)
}

@Test func averageIsTheFourFullWeeksBefore() throws {
    // 8 sets three weeks ago and 4 last Sunday: 12 / 4 = 3 a week. Five weeks ago is out.
    let v = try #require(volume([(-21, sets("bench_press", 8)), (-1, sets("bench_press", 4)), (-29, sets("bench_press", 9)),
                                 (1, sets("bench_press", 2))]))
    #expect(row(.chest, v) == .init(muscle: .chest, sets: 2, average: 3))
    #expect(v.averageBalance == .init(push: 3, pull: 0))
}

@Test func warmUpsAndStretchesAreNotVolume() throws {
    let v = try #require(volume([(0, sets("bench_press", 2, kg: 40) + sets("bench_press", 3, kg: 80) + sets("stretch", 2))]))
    #expect(row(.chest, v)?.sets == 3)
    #expect(v.unassignedSets == 0)
}

@Test func anUnnamedSetIsReportedNotGuessed() throws {
    let v = try #require(volume([(0, [.init(reps: 12)] + sets("bench_press", 1))]))
    #expect(v.unassignedSets == 1)
    #expect(row(.chest, v)?.sets == 1)
}

@Test func nothingWithoutStrength() {
    #expect(volume([]) == nil)
    #expect(volume([(-40, sets("bench_press", 4)), (0, sets("stretch", 1))]) == nil)
}

@Test func pushAndPullCountWholeSets() throws {
    let push = ["bench_press", "overhead_press", "dip", "lateral_raise"]
    let pull = ["barbell_row", "pull_up", "bicep_curl", "face_pull", "rear_delt_fly"]
    let neither = ["back_squat", "dead_bug"]
    let v = try #require(volume([(0, (push + pull + neither).flatMap { sets($0, 1) })]))
    #expect(v.balance == .init(push: 4, pull: 5))
}

@Test func aSetOfBothSidesIsNeither() {
    #expect(MuscleVolume.side(of: [.chest, .lats]) == nil)
    #expect(MuscleVolume.side(of: [.shoulders, .triceps, .traps]) == \.push)   // handstand push-up
    #expect(MuscleVolume.side(of: [.quads, .glutes, .shoulders]) == nil)
}
