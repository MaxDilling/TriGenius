import SwiftUI
import WidgetKit

// MARK: - Weekly Target Widget View
//
// Renders the weekly rings per sport from the latest snapshot the app wrote.
// systemMedium shows them with their figures; systemSmall shows compact rings, four as
// two by two, to keep the at-a-glance parity with the dashboard.

struct WeeklyTargetWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WeeklyTargetSnapshot

    private var disciplines: [WeeklyTargetSnapshot.Entry] { snapshot.disciplines }

    var body: some View {
        switch family {
        case .systemSmall:
            smallBody
        default:
            mediumBody
        }
    }

    // MARK: Medium — labeled rings

    private var mediumBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            HStack(spacing: 12) {
                ForEach(disciplines, id: \.sport) { entry in
                    WidgetRing(entry: entry, diameter: 50, lineWidth: 6, showLabels: true)
                        .frame(maxWidth: .infinity)
                }
            }.frame(maxHeight: .infinity)

        }
    }

    // MARK: Small — compact rings

    private var smallBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This Week")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Grid(horizontalSpacing: 6, verticalSpacing: 10) {
                ForEach(rows, id: \.first?.sport) { row in
                    GridRow {
                        ForEach(row, id: \.sport) { entry in
                            WidgetRing(entry: entry, diameter: disciplines.count > 3 ? 42 : 34, lineWidth: 5, showLabels: false)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var rows: [[WeeklyTargetSnapshot.Entry]] {
        disciplines.count > 3 ? [Array(disciplines.prefix(2)), Array(disciplines.dropFirst(2))] : [disciplines]
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Weekly Target")
                .font(.caption.weight(.semibold))
            Spacer()
            Text(weekRange)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var weekRange: String {
        let cal = Calendar.current
        let end = cal.date(byAdding: .day, value: 6, to: snapshot.weekStart) ?? snapshot.weekStart
        let fmt = DateFormatter()
        fmt.dateFormat = "d MMM"
        return "\(fmt.string(from: snapshot.weekStart)) – \(fmt.string(from: end))"
    }
}
