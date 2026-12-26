import Foundation

// MARK: - Calendar Tool Handler
//
// Always registered (like ProfileToolHandler), independent of the active data
// source. Exposes the athlete's real-world schedule so the coach can plan
// workouts around busy days. As a JSON-Schema tool it works for both backends
// automatically — no backend-specific code.

@MainActor
final class CalendarToolHandler: CoachToolHandler {
    private let calendar = CalendarService.shared

    var definitions: [ToolDefinition] {
        [
            ToolDefinition(
                name: "read_calendar_availability",
                description: "Read the athlete's real-world schedule (busy/free windows) from their device calendar for a date range. Returns per-day busy minutes and the events that take the athlete's time. Birthdays and events marked \"free\" are left out, so a day without events is free. Use ONLY when the athlete has NOT named a day/time, or when planning several days ahead. When the athlete states a time (\"tomorrow 08:00\"), schedule it directly — and treat their own calendar entries about training as plans, never as conflicts.",
                parameters: [
                    "type": "object",
                    "properties": [
                        "start_date": ["type": "string", "description": "Start date in YYYY-MM-DD format. Defaults to today."],
                        "end_date": ["type": "string", "description": "End date in YYYY-MM-DD format. Defaults to 7 days after the start."]
                    ],
                    "required": []
                ]
            )
        ]
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard name == "read_calendar_availability" else {
            return "Unknown calendar tool: \(name)"
        }

        let granted = await calendar.requestAccess()
        guard granted else {
            return "Calendar access is not granted. Ask the athlete to allow it in TriGenius under Settings → Calendar Access to plan around their schedule."
        }

        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = (arguments["start_date"] as? String).flatMap(DateFormatter.ymd.date(from:)) ?? today
        let defaultEnd = cal.date(byAdding: .day, value: 7, to: start) ?? start
        let end = (arguments["end_date"] as? String).flatMap(DateFormatter.ymd.date(from:)) ?? defaultEnd

        let days = calendar.availability(from: start, to: max(start, end))
        let payload: [[String: Any]] = days.map { day in
            [
                "date": DateFormatter.ymd.string(from: day.date),
                "busy_minutes": day.busyMinutes,
                "all_day_event": day.allDay,
                "events": day.windows.filter(\.blocks).map { w -> [String: Any] in
                    [
                        "title": w.title,
                        "all_day": w.isAllDay,
                        "start": Self.timeFormatter.string(from: w.start),
                        "end": Self.timeFormatter.string(from: w.end),
                        "duration_minutes": w.durationMinutes
                    ]
                }
            ]
        }
        let data: [String: Any] = [
            "days": payload,
            "count": payload.count,
            "range": ["start": DateFormatter.ymd.string(from: start), "end": DateFormatter.ymd.string(from: max(start, end))]
        ]
        let json = String(compactJSON: data)
        return "✓ Calendar availability for \(payload.count) day(s)\n\(json)"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
