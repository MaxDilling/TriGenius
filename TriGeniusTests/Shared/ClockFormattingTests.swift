import Testing
import Foundation
@testable import TriGenius

// Pins for the one pace/clock formatter: it rounds to the nearest unit shown, and a
// carry reaches the minutes instead of reading ":60".

@Test func mmss_roundsToTheNearestSecond() {
    #expect(MMSS.format(254.7) == "4:15")
    #expect(MMSS.format(254.4) == "4:14")
    #expect(MMSS.format(299.6) == "5:00")
}

@Test func mmss_paceFromSpeed() {
    // 1000 m / 3.926 m/s = 254.7 s; 100 m / 1.25 m/s = 80 s.
    #expect(MMSS.pace(speed: 3.926, over: 1000) == "4:15")
    #expect(MMSS.pace(speed: 1.25, over: 100) == "1:20")
    #expect(MMSS.pace(speed: 0, over: 1000) == nil)
}

@Test func mmss_tenthsCarryIntoTheMinute() {
    #expect(MMSS.tenths(5.04) == "0:05.0")
    #expect(MMSS.tenths(70.937) == "1:10.9")
    #expect(MMSS.tenths(59.96) == "1:00.0")
}

@Test func mmss_elapsedAddsHoursFromAnHour() {
    #expect(MMSS.elapsed(3599) == "59:59")
    #expect(MMSS.elapsed(3599.6) == "1:00:00")
    #expect(MMSS.elapsed(4324) == "1:12:04")
}

@Test func mmss_parse() {
    #expect(MMSS.parse("4:15") == 255)
    #expect(MMSS.parse("4") == 240)
    #expect(MMSS.parse("4:75") == nil)
}

@Test func minuteOfDay_roundTrip() {
    #expect(MinuteOfDay.format(425) == "07:05")
    #expect(MinuteOfDay.of(MinuteOfDay.date(425, on: Date(timeIntervalSince1970: 1_780_000_000))) == 425)
}

/// The coach's prompt and the Performance page read the same threshold the same way.
@Test func thresholdPace_readsTheSameInPromptAndUI() {
    let speed = 1000 / 254.7
    let snapshot = PerformanceSnapshot(cyclingFTP: nil, runningFTP: nil, cssPaceSeconds: 95.6,
                                       lactateThrHR: nil, maxHR: nil, lactateThrPaceSeconds: 254.7,
                                       vo2maxRunning: nil, vo2maxCycling: nil, weightKg: nil)
    #expect(snapshot.lactateThrPaceFormatted == "4:15")
    #expect(snapshot.lactateThrPaceFormatted == MMSS.pace(speed: speed, over: 1000))
    #expect(snapshot.cssPaceFormatted == "1:36")
}

@Test func minuteOfDay_parsesATimeOfDayOnly() {
    #expect(MinuteOfDay.parse("07:05") == 425)
    #expect(MinuteOfDay.parse("7:05:59") == 425)
    #expect(MinuteOfDay.parse("24:00") == nil)
    #expect(MinuteOfDay.parse("7") == nil)
}
