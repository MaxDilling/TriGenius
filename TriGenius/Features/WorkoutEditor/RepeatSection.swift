import SwiftUI

/// The editor's repeat settings: how often, on which weekdays, until when. "Every Week"
/// alone repeats a plan on its own weekday, so a weekly class is one choice.
struct RepeatSection: View {
    /// What the rule is edited from.
    enum Place {
        /// A plan that doesn't repeat yet: its own day is always one of the weekdays.
        case plan
        /// One day of a series.
        case series
        /// A library template, which has no day: the rule carries its start and time.
        case template
    }

    @Binding var rule: Recurrence?
    /// The rule in force, nil when it doesn't repeat yet.
    let saved: Recurrence?
    let day: Date
    let startMinute: Int?
    let place: Place
    /// The provider the plan was made at, while it is still the provider's.
    var provider: String?

    private enum Ending: Hashable { case never, on, after }

    private var weekday: Int { Calendar.current.component(.weekday, from: day) }

    var body: some View {
        Section {
            Picker("Repeat", selection: interval) {
                Text("Never").tag(0)
                Text("Every Week").tag(1)
                ForEach(2..<5) { Text("Every \($0) Weeks").tag($0) }
            }
            if rule != nil {
                weekdays
                if place == .template {
                    if startsLater { DatePicker("Starts", selection: start, displayedComponents: .date) }
                    timeRow
                }
                Picker("Ends", selection: ending) {
                    Text("Never").tag(Ending.never)
                    Text("On Date").tag(Ending.on)
                    Text("After").tag(Ending.after)
                }
                if rule?.until != nil {
                    DatePicker("Last Day", selection: until, in: firstDay..., displayedComponents: .date)
                }
                if let count = rule?.count {
                    Stepper("\(count) sessions", value: Binding(get: { count }, set: { rule?.count = $0 }), in: max(2, done + 1)...104)
                }
            }
        } footer: {
            if let footer { Text(footer) }
        }
        .onChange(of: day) { old, _ in
            // A new series follows the plan's day.
            guard place == .plan, var rule else { return }
            let previous = Calendar.current.component(.weekday, from: old)
            if rule.weekdays == [previous] { rule.weekdays = [weekday] } else if !rule.weekdays.contains(weekday) { rule.weekdays.append(weekday) }
            if let until = rule.until, until < DateFormatter.ymd.string(from: day) { rule.until = DateFormatter.ymd.string(from: defaultEnd) }
            self.rule = rule
        }
    }

    private var footer: String? {
        guard rule != nil else {
            guard saved != nil else { return nil }
            return place == .template ? "Its open workouts from today on are deleted."
                : "The other open workouts of the series from today on are deleted. This one stays."
        }
        return switch place {
        case .plan where provider != nil:
            "TriGenius takes this workout over from \(provider ?? ""): from now on change, move and delete it here. Planned 4 weeks ahead and kept as a template in your library."
        case .plan: "Planned 4 weeks ahead and kept as a template in your library."
        case .series: "Repeat changes the whole series, everything else only this day. To change every workout, edit the series."
        case .template: "Planned 4 weeks ahead. Changes here reach every workout of the series that you haven’t changed yourself and that is more than 4 days away."
        }
    }

    // MARK: Weekdays

    private var weekdays: some View {
        HStack(spacing: Theme.Spacing.xs) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                let isOn = rule?.weekdays.contains(day) == true
                Button { toggle(day) } label: {
                    Text(Calendar.current.veryShortStandaloneWeekdaySymbols[day - 1])
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isOn ? Color.white : .primary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(isOn ? Color.accentColor : Color.secondary.opacity(0.15), in: .circle)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }

    /// The plan's own day and the last one left can't be turned off.
    private func toggle(_ day: Int) {
        guard var days = rule?.weekdays else { return }
        if let index = days.firstIndex(of: day) {
            guard days.count > 1, place != .plan || day != weekday else { return }
            days.remove(at: index)
        } else {
            days.append(day)
        }
        rule?.weekdays = days
    }

    // MARK: Values

    /// Weeks between two sessions; 0 for never. Turned back on, a series keeps its rule.
    private var interval: Binding<Int> {
        Binding(get: { rule?.intervalWeeks ?? 0 }, set: { weeks in
            guard weeks > 0 else { rule = nil; return }
            if rule == nil {
                rule = saved ?? Recurrence(weekdays: [weekday], start: DateFormatter.ymd.string(from: day), startMinute: startMinute)
            }
            rule?.intervalWeeks = weeks
        })
    }

    private var timeRow: some View {
        HStack {
            Text("Time")
            Spacer()
            if let minute = rule?.startMinute {
                DatePicker("Time", selection: Binding(get: { MinuteOfDay.date(minute, on: .now) },
                                                      set: { rule?.startMinute = MinuteOfDay.of($0) }),
                           displayedComponents: .hourAndMinute).labelsHidden()
                Button("Remove Time", systemImage: "xmark.circle.fill") { rule?.startMinute = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.tertiary)
            } else {
                Button("Add Time") { rule?.startMinute = 18 * 60 }.buttonStyle(.borderless)
            }
        }
    }

    private var firstDay: Date { rule.flatMap { DateFormatter.ymd.date(from: $0.start) }.map { place == .plan ? day : $0 } ?? day }
    private var startsLater: Bool { saved == nil || firstDay >= Calendar.current.startOfDay(for: .now) }
    private var defaultEnd: Date { Calendar.current.date(byAdding: .month, value: 3, to: max(firstDay, .now)) ?? day }

    /// Sessions of the block that lie behind.
    private var done: Int {
        guard let saved, let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: .now) else { return 0 }
        return saved.elapsed + saved.slots(through: yesterday).count
    }

    private var start: Binding<Date> {
        Binding(get: { firstDay }, set: { rule?.start = DateFormatter.ymd.string(from: $0) })
    }

    private var until: Binding<Date> {
        Binding(get: { rule?.until.flatMap(DateFormatter.ymd.date(from:)) ?? defaultEnd },
                set: { rule?.until = DateFormatter.ymd.string(from: $0) })
    }

    private var ending: Binding<Ending> {
        Binding(get: { rule?.until != nil ? .on : rule?.count != nil ? .after : .never }, set: { ending in
            rule?.until = ending == .on ? DateFormatter.ymd.string(from: defaultEnd) : nil
            rule?.count = ending == .after ? max(6, done + 1) : nil
        })
    }
}
