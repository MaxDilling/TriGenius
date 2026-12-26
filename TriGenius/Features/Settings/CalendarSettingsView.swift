import SwiftUI

// MARK: - Calendar

struct CalendarSettingsView: View {
    var body: some View {
        List {
            Section {
                CalendarAccessSection()
            } footer: {
                Text("Lets the coach read your calendar's busy/free windows to plan workouts around busy days. Read-only — TriGenius never changes your events.")
            }
        }
        .navigationTitle("Calendar Access")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Shows the device-calendar access state and a button to grant it. The coach's
/// `read_calendar_availability` tool also requests access on first use; this just
/// lets the athlete opt in up front.
struct CalendarAccessSection: View {
    @State private var state = CalendarService.shared.accessState
    @State private var isWorking = false

    var body: some View {
        Group {
            switch state {
            case .authorized:
                Label("Calendar access granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.Palette.success)
                    .font(.caption)
                CalendarSelectionList()
            case .notDetermined:
                Button {
                    Task {
                        isWorking = true
                        _ = await CalendarService.shared.requestAccess()
                        state = CalendarService.shared.accessState
                        isWorking = false
                    }
                } label: {
                    if isWorking { ProgressView() }
                    else { Label("Grant calendar access", systemImage: "calendar.badge.plus") }
                }
                .disabled(isWorking)
            case .denied:
                Label("Calendar access denied — enable it in the Settings app.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Palette.warning)
                    .font(.caption)
            }
        }
        .task { state = CalendarService.shared.accessState }
    }
}

// MARK: - Calendar Selection

/// Lets the athlete pick which device calendars the coach should consider.
/// Toggling a calendar off (e.g. a shared family calendar) writes its identifier
/// to `CalendarService.excludedCalendarIdentifiers`; calendars added later are
/// included by default.
private struct CalendarSelectionList: View {
    @State private var calendars: [CalendarInfo] = []
    @State private var excluded: Set<String> = CalendarService.shared.excludedCalendarIdentifiers

    var body: some View {
        Group {
            DisclosureGroup("Calendars considered (\(calendars.count - excluded.count)/\(calendars.count))") {
                ForEach(groupedSources, id: \.self) { source in
                    ForEach(calendars.filter { $0.sourceTitle == source }) { cal in
                        Toggle(isOn: binding(for: cal.id)) {
                            HStack(spacing: Theme.Spacing.s) {
                                Circle()
                                    .fill(Color(hex: cal.colorHex))
                                    .frame(width: 10, height: 10)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(cal.title)
                                    if cal.isSubscribed {
                                        Text("Shared")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .task { calendars = CalendarService.shared.availableCalendars() }
    }

    private var groupedSources: [String] {
        var seen = Set<String>()
        return calendars.compactMap { seen.insert($0.sourceTitle).inserted ? $0.sourceTitle : nil }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !excluded.contains(id) },
            set: { include in
                if include { excluded.remove(id) } else { excluded.insert(id) }
                CalendarService.shared.excludedCalendarIdentifiers = excluded
            }
        )
    }
}
