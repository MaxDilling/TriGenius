import EventKit
import Foundation
import Testing
@testable import TriGenius

// Pins which calendar events take the athlete's time, and what a day adds up to.

private let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000))
private let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: day)!

private func event(from hour: Double = 0, hours: Double = 24, allDay: Bool = false, blocks: Bool = true) -> BusyWindow {
    let start = day.addingTimeInterval(hour * 3600)
    return BusyWindow(id: UUID().uuidString, title: "", start: start, end: start.addingTimeInterval(hours * 3600),
                      isAllDay: allDay, blocks: blocks)
}

@Test func busyWindow_onlyFreeEventsAndBirthdaysDontBlock() {
    #expect(!BusyWindow.blocks(.free, in: .calDAV))
    #expect(!BusyWindow.blocks(.notSupported, in: .birthday))
    #expect(BusyWindow.blocks(.busy, in: .calDAV))
    #expect(BusyWindow.blocks(.tentative, in: .calDAV))
    #expect(BusyWindow.blocks(.unavailable, in: .exchange))
    #expect(BusyWindow.blocks(.notSupported, in: .subscription))
}

@Test func dayAvailability_countsBlockingEventsClippedToTheDay() {
    // 9–11 blocks 120 min, 23–01 counts 60 of its 120, the free 12–15 none.
    let availability = DayAvailability(date: day, end: nextDay, windows: [
        event(from: 9, hours: 2), event(from: 23, hours: 2), event(from: 12, hours: 3, blocks: false),
        event(from: 30, hours: 1),
    ])
    #expect(availability.busyMinutes == 180)
    #expect(!availability.allDay)
    #expect(availability.windows.count == 3)
}

@Test func dayAvailability_aFreeAllDayEventLeavesTheDayOpen() {
    let birthday = DayAvailability(date: day, end: nextDay, windows: [event(allDay: true, blocks: false)])
    #expect(!birthday.allDay)
    #expect(DaySegments.states(for: birthday).values.allSatisfy { $0 == .free })
    let trip = DayAvailability(date: day, end: nextDay, windows: [event(allDay: true)])
    #expect(trip.allDay)
    #expect(trip.busyMinutes == 0)
    #expect(DaySegments.states(for: trip).values.allSatisfy { $0 == .busy })
}

@Test func dayAvailability_aFreeEventLeavesItsPartOfTheDayFree() {
    let states = DaySegments.states(for: DayAvailability(date: day, end: nextDay, windows: [event(blocks: false)]))
    #expect(states.values.allSatisfy { $0 == .free })
}
