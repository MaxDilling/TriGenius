import SwiftUI

/// A time of day that may stay open, as a labelled form row.
struct OptionalTimeRow: View {
    let title: String
    @Binding var minute: Int?

    init(_ title: String, minute: Binding<Int?>) {
        self.title = title
        _minute = minute
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                if minute != nil { Button("Clear") { minute = nil }.buttonStyle(.borderless) }
                DatePicker(title, selection: $minute.time, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .opacity(minute == nil ? 0.5 : 1)
            }
        }
    }
}

/// The same as controls alone: "Add Time" until there is one, `suggested` to begin with.
struct OptionalTimePicker: View {
    @Binding var minute: Int?
    let suggested: () -> Int

    var body: some View {
        if minute == nil {
            Button("Add Time") { minute = suggested() }.buttonStyle(.borderless)
        } else {
            DatePicker("Time", selection: $minute.time, displayedComponents: .hourAndMinute).labelsHidden()
            Button("Remove Time", systemImage: "xmark.circle.fill") { minute = nil }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
        }
    }
}

private extension Binding<Int?> {
    /// Midnight while there is none.
    var time: Binding<Date> {
        Binding<Date>(get: { MinuteOfDay.date(wrappedValue ?? 0, on: .now) },
                      set: { wrappedValue = MinuteOfDay.of($0) })
    }
}
