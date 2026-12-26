import Testing
import Foundation
@testable import TriGenius

// Pins when a short night makes the app suggest an easier day: under 6 h, 1.5 h below the
// athlete's own mean, and a hard session today.

private let today = DateFormatter.ymd.date(from: "2026-06-20")!

private func nights(_ last: Double, usual: Double = 7.5, count: Int = 10) -> [MetricPoint] {
    (0...count).reversed().map { ago in
        MetricPoint(date: Calendar.current.date(byAdding: .day, value: -ago, to: today)!, value: ago == 0 ? last : usual)
    }
}

@Test @MainActor func sleepSignal_onlyForAShortNightBeforeAHardSession() {
    func signal(_ nights: some Sequence<MetricPoint>, _ session: String? = "Threshold") -> ProactiveSignal? {
        ProactiveCoach.sleepSignal(nights: Array(nights), today: today, hardSession: session)
    }
    #expect(signal(nights(5))?.message == "Only 5:00h of sleep, you usually get 7:30h. Threshold can wait or be easier today.")
    #expect(signal(nights(6.1)) == nil)
    #expect(signal(nights(5.5, usual: 6.5)) == nil)
    #expect(signal(nights(5), nil) == nil)
    #expect(signal(nights(5, count: 5)) == nil)
    // Last night isn't recorded: yesterday's night says nothing about today.
    #expect(signal(nights(5).dropLast()) == nil)
}
