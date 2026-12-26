import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `Trend`. Update alongside Analytics/Trend.swift.

private let cal = Calendar.current
/// A Wednesday.
private let today = cal.date(byAdding: .day, value: 2, to: TrainingVolume.weekStart(of: Date(timeIntervalSince1970: 1_700_000_000)))!
private func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today)! }

/// 21 days alternating 48 and 50, then 7 at `recent`; day −27 … today.
private func signal(recent: Double, skipping: Set<Int> = []) -> [MetricPoint] {
    (-27...0).filter { !skipping.contains($0) }.map {
        MetricPoint(date: day($0), value: $0 > -7 ? recent : $0.isMultiple(of: 2) ? 50 : 48)
    }
}

/// Before: 11 × 48, 10 × 50 → mean 1028/21, sum of squares 4·11·10/21, variance 1.0476.
/// Its standard error is √(1.0476 × (1/21 + 1/7)) = 0.4467, so +0.9 bpm clears it twice over.
@Test func aLevelThatLeftItsScatterIsATrend() throws {
    let trend = try #require(Trend.daily("resting_hr", points: signal(recent: 50), minChange: 0.5, today: today))
    #expect(abs(trend.change.before - 1028.0 / 21) < 1e-9)
    #expect(trend.change.recent == 50)
    #expect(trend.change.isRise)
    #expect(abs(trend.change.certainty - (50 - 1028.0 / 21) / 0.44670) < 1e-3)
    #expect(trend.values.count == 28)
}

@Test func aDifferenceInsideTheScatterIsNone() {
    // 49.8 − 48.952 = 0.848 is 1.9 standard errors.
    #expect(Trend.daily("resting_hr", points: signal(recent: 49.8), minChange: 0.5, today: today) == nil)
}

@Test func aDifferenceBelowTheSmallestWorthStatingIsNone() {
    #expect(Trend.daily("resting_hr", points: signal(recent: 50), minChange: 1.1, today: today) == nil)
}

/// 4 of 7 and 11 of 21 days are enough, 3 or 10 are not.
@Test func eachSideNeedsMoreThanHalfItsDays() {
    func found(_ skipping: Set<Int>) -> Bool {
        Trend.daily("resting_hr", points: signal(recent: 60, skipping: skipping), minChange: 0.5, today: today) != nil
    }
    #expect(found([0, -1, -2]))
    #expect(!found([0, -1, -2, -3]))
    #expect(found(Set(-27 ... -18)))
    #expect(!found(Set(-27 ... -17)))
}

@Test func aConstantSignalThatMovedIsATrend() {
    let change = Trend.Change(before: [7, 7, 7], recent: [8, 8])
    #expect(change?.isReal == true)
    #expect(Trend.Change(before: [7, 7, 7], recent: [7, 7])?.isReal == false)
}

// MARK: - Volume

/// One run per listed week, `km[0]` twelve full weeks before this one; `thisWeek` runs today.
@MainActor
private func runs(_ km: [Double], thisWeek: Double = 0) -> [ActivityListItem] {
    let start = Trend.volumeStart(today: today)
    return zip(km + [thisWeek], km.indices.map { cal.date(byAdding: .day, value: 7 * $0 + 1, to: start)! } + [today])
        .filter { $0.0 > 0 }
        .map { km, date in
            ActivityListItem(WorkoutRecord(id: "\(date)", source: "garmin", date: date, sport: "running", name: "Run",
                                           isCompleted: true, durationMinutes: km * 6, distanceKm: km, tss: 50),
                             strengthSets: nil)
        }
}

/// Before: 20, 24 alternating → 22, sd √(8·4/7) = 2.138; se 2.138 × √(1/8 + 1/4) = 1.309.
@MainActor
@Test func volumeComparesFullWeeksOnly() throws {
    let items = runs([20, 24, 20, 24, 20, 24, 20, 24, 30, 30, 34, 26], thisWeek: 90)
    let trend = try #require(Trend.volume(.run, items: items, firstWorkout: .distantPast, today: today))
    #expect(trend.change.before == 22)
    #expect(trend.change.recent == 30)
    #expect(abs(trend.change.certainty - 6.110) < 1e-3)
    #expect(Trend.volume(nil, items: items, firstWorkout: .distantPast, today: today)?.change.recent == 180)
    #expect(Trend.volume(.swim, items: items, firstWorkout: .distantPast, today: today) == nil)
}

@MainActor
@Test func aWeekOffCountsAsZeroAndOneBeforeTheHistoryNot() {
    let stopped = Trend.volume(.run, items: runs([20, 24, 20, 24, 20, 24, 20, 24, 0, 0, 0, 0]),
                               firstWorkout: .distantPast, today: today)
    #expect(stopped?.change.recent == 0)
    // Only 4 of the 8 weeks before lie in the history.
    let begun = cal.date(byAdding: .day, value: 7 * 4, to: Trend.volumeStart(today: today))!
    #expect(Trend.volume(.run, items: runs([0, 0, 0, 0, 20, 24, 20, 24, 40, 40, 40, 40]),
                         firstWorkout: begun, today: today) == nil)
}

@MainActor
@Test func aSportDoneNowAndThenHasNoTrend() {
    #expect(Trend.volume(.run, items: runs([0, 0, 0, 0, 0, 0, 0, 0, 0, 12, 0, 12]),
                         firstWorkout: .distantPast, today: today) == nil)
    #expect(Trend.volume(.run, items: runs([0, 0, 0, 0, 0, 0, 0, 0, 10, 12, 0, 12]),
                         firstWorkout: .distantPast, today: today)?.change.before == 0)
}
