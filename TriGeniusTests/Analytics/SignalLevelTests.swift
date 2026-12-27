import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `SignalLevel`. Update alongside Analytics/SignalLevel.swift.

private let cal = Calendar.current
private let origin = cal.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
private func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: origin)! }

/// One reading a day, `level` ± 1 alternating.
private func signal(_ days: Range<Int>, _ level: (Int) -> Double) -> [MetricPoint] {
    days.map { MetricPoint(date: day($0), value: level($0) + ($0.isMultiple(of: 2) ? 1 : -1)) }
}

@Test func aScatteredSignalHasAFlatLineAndNoTrend() throws {
    let level = SignalLevel(signal(0..<200) { _ in 50 }, from: day(100), minChange: 0.5)
    #expect(level.line.count == 100)
    #expect(level.line.allSatisfy { abs($0.value - 50) < 1e-9 })
    #expect(level.stretches.count == 1)
    #expect(level.stretches[0].isRise == nil)
    #expect(!level.isReal)
    // 100 readings one away from the mean: deviation √(100 / 99).
    let usual = try #require(level.usual)
    #expect(abs(usual.upperBound - 51.005038) < 1e-6)
    #expect(abs(usual.lowerBound - 48.994962) < 1e-6)
}

/// From day 100 the level is 10 higher, and the average has followed by day 127.
@Test func theLineIsMarkedWhereTheLevelRose() throws {
    let level = SignalLevel(signal(0..<200) { $0 < 100 ? 50 : 60 }, from: nil, minChange: 0.5)
    #expect(level.stretches.map(\.isRise) == [nil, true, nil])
    let rise = level.stretches[1].points
    // Each day is judged by the comparison two weeks later. Four new readings (day 103) differ
    // by 1.43 at a standard error of 0.272, three by only 1.07. At the other end 12 new
    // readings among the four weeks before still leave 5.71 / 1.374 = 4.2, 13 only 3.9: day
    // 125 is the last one marked, and day 126 closes the stretch.
    #expect(rise.first?.date == day(89))
    #expect(rise.last?.date == day(126))
    let change = try #require(level.change)
    #expect(change.before == 50)
    #expect(change.recent == 60)
    #expect(level.isReal)
}

@Test func aFallIsNoRise() {
    let level = SignalLevel(signal(0..<200) { $0 < 100 ? 60 : 50 }, from: nil, minChange: 0.5)
    #expect(level.stretches.map(\.isRise) == [nil, false, nil])
}

@Test func aChangeTooSmallToStateIsNone() {
    let level = SignalLevel(signal(0..<200) { $0 < 100 ? 50 : 60 }, from: nil, minChange: 11)
    #expect(level.stretches.count == 1)
    #expect(level.change != nil)
    #expect(!level.isReal)
}

/// A month cannot hold two times four weeks, so it compares with the four before.
@Test func aShortRangeComparesWithTheWeeksBeforeIt() throws {
    let level = SignalLevel(signal(0..<200) { $0 < 172 ? 50 : 60 }, from: day(170), minChange: 0.5)
    let change = try #require(level.change)
    #expect(change.before == 50)
    #expect(change.recent == 60)
    #expect(level.isReal)
}

/// 15 of 28 days carry an average, 14 do not.
@Test func theLineNeedsMoreThanHalfTheDays() {
    #expect(SignalLevel(signal(0..<14) { _ in 50 }, from: nil, minChange: 0.5).line.isEmpty)
    #expect(SignalLevel(signal(0..<14) { _ in 50 }, from: nil, minChange: 0.5).usual == nil)
    #expect(SignalLevel(signal(0..<15) { _ in 50 }, from: nil, minChange: 0.5).line.map(\.date) == [day(14)])
}

/// A shorter average follows sooner; what counts as a change stays judged over four weeks.
@Test func theAverageSpanChangesTheLineButNotTheTrend() throws {
    let points = signal(0..<200) { $0 < 100 ? 50 : 60 }
    let week = SignalLevel(points, from: nil, average: 7, minChange: 0.5), month = SignalLevel(points, from: nil, minChange: 0.5)
    // Day 106 ends the first full week of the new level: four even days, three odd.
    #expect(abs(try #require(week.line.first { $0.date == day(106) }).value - (60 + 1.0 / 7)) < 1e-9)
    #expect(try #require(month.line.first { $0.date == day(106) }).value < 53)
    #expect(week.change == month.change)
    #expect(week.stretches.map(\.isRise) == [nil, true, nil])
}

@Test func missingWeeksBreakTheLine() {
    let points = signal(0..<60) { _ in 50 } + signal(100..<160) { _ in 50 }
    let level = SignalLevel(points, from: nil, minChange: 0.5)
    #expect(level.stretches.count == 2)
    #expect(level.stretches[0].points.last?.date == day(59))
    #expect(level.stretches[1].points.first?.date == day(114))
}

@Test func anEmptyRangeHasNoLevel() {
    let level = SignalLevel(signal(0..<60) { _ in 50 }, from: day(100), minChange: 0.5)
    #expect(level.line.isEmpty && level.stretches.isEmpty && level.usual == nil && level.change == nil && !level.isReal)
}
