import SwiftUI

/// One compact workout row — date column, sport disc, title over summary, chevron —
/// as the label of a `NavigationLink`. Rows in one card are split by a
/// `Separator`, which starts under the disc.
struct WorkoutRow: View {
    let date: Date
    let family: SportFamily
    let title: String
    let summary: String
    var checkmark = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            DateColumn(date: date)
            SportBadge(family: family)

            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(1)
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)

            if checkmark {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.Palette.success)
            }
            Chevron()
        }
        .padding(.vertical, Theme.Spacing.m)
        .padding(.horizontal, Theme.Spacing.l)
        .contentShape(.rect)
    }

    /// The date column's width, which grows with the day number.
    struct DateColumnWidth: ViewModifier {
        @ScaledMetric(relativeTo: .title2) private var width = 34

        func body(content: Content) -> some View { content.frame(width: width) }
    }

    struct Separator: View {
        var body: some View {
            HStack(spacing: Theme.Spacing.m) {
                Color.clear.frame(height: 0).modifier(DateColumnWidth())
                VStack { Divider() }
            }
            .padding(.leading, Theme.Spacing.l)
            .padding(.trailing, Theme.Spacing.m)
        }
    }

    struct DateColumn: View {
        let date: Date

        var body: some View {
            let isToday = Calendar.current.isDateInToday(date)
            VStack(spacing: 2) {
                Text(date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.caption).foregroundStyle(isToday ? Color.accentColor : .secondary)
                Text(date.formatted(.dateTime.day()))
                    .font(.title2.bold())
                    .foregroundStyle(isToday ? Color.accentColor : .primary)
            }
            .lineLimit(1)
            .modifier(DateColumnWidth())
        }
    }

    struct SportBadge: View {
        let family: SportFamily

        var body: some View {
            Image(systemName: family.icon)
                .font(.headline)
                .foregroundStyle(family.color)
                .frame(width: 44, height: 44)
                .background(family.color.opacity(0.25), in: .circle)
        }
    }
}
