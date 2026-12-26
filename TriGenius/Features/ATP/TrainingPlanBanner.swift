//  TrainingPlanBanner.swift
//  The plan line under the Dashboard greeting: current period and
//  the countdown to the next A event. Tapping it opens the Plan page.

import SwiftUI

extension ATPPlan {
    var currentWeek: ATPWeekPlan? { weeks.current() }
}

struct TrainingPlanBanner: View {
    let plan: ATPPlan

    /// The next upcoming A event (else the last A on the plan), the taper anchor.
    private var targetEvent: ATPEventInput? {
        let today = Calendar.current.startOfDay(for: Date())
        let aEvents = plan.events.filter { $0.priority == .a }
        return aEvents.first { $0.date >= today } ?? aEvents.last
    }

    private var daysUntilEvent: Int? {
        targetEvent.map {
            Calendar.current.dateComponents([.day],
                from: Calendar.current.startOfDay(for: Date()),
                to: Calendar.current.startOfDay(for: $0.date)).day ?? 0
        }
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if let period = plan.currentWeek?.period {
                Circle().fill(period.tint).frame(width: 8, height: 8)
                Text(period.label).fontWeight(.semibold).foregroundStyle(period.tint)
            } else {
                Text("Tap to set up your plan")
            }
            if let event = targetEvent, let days = daysUntilEvent {
                // Only the name gives way on a narrow screen — the countdown stays whole.
                Label(event.name.isEmpty ? event.eventType.label : event.name, systemImage: "flag.fill")
                    .layoutPriority(-1)
                Text(days >= 0 ? "· \(days) d" : "· past")
            }
            Chevron()
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
