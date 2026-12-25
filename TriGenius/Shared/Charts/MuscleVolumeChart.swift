import SwiftUI

// MARK: - Muscle volume chart
//
// A bar per muscle for this week's hard sets, on one scale, with a mark at the four-week
// average. `limit` shows only the most trained ones.

struct MuscleVolumeChart: View {
    let volume: MuscleVolume
    var limit: Int?

    var body: some View {
        let rows = volume.rows.prefix(limit ?? volume.rows.count)
        let top = max(rows.map { max($0.sets, $0.average) }.max() ?? 0, 1)
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Grid(alignment: .leading, horizontalSpacing: Theme.Spacing.m, verticalSpacing: Theme.Spacing.s) {
                ForEach(rows) { row in
                    let isUntrained = row.sets == 0 && row.average == 0
                    GridRow {
                        Text(row.muscle.label).font(.subheadline)
                        bar(row, top: top)
                        HStack(spacing: Theme.Spacing.xs) {
                            Text(Self.sets(row.sets)).fontWeight(.semibold)
                            Text("/ \(Self.sets(row.average))").foregroundStyle(.secondary)
                        }
                        .font(.subheadline).monospacedDigit()
                        .gridColumnAlignment(.trailing)
                    }
                    .opacity(isUntrained ? 0.45 : 1)
                }
            }
            HStack(spacing: Theme.Spacing.l) {
                HStack(spacing: Theme.Spacing.xs) {
                    Capsule().fill(Theme.Palette.strength).frame(width: 14, height: 7)
                    Text("Hard sets this week")
                }
                HStack(spacing: Theme.Spacing.xs) {
                    averageMark.frame(height: 12)
                    Text("4-week average")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func bar(_ row: MuscleVolume.Row, top: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.Palette.strength.opacity(0.15)).frame(height: 8)
                if row.sets > 0 {
                    Capsule().fill(Theme.Palette.strength)
                        .frame(width: max(8, geo.size.width * row.sets / top), height: 8)
                }
                if row.average > 0 {
                    averageMark
                        .offset(x: (geo.size.width - 3) * row.average / top)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 14)
    }

    private var averageMark: some View {
        Capsule().fill(.primary).frame(width: 3)
            .overlay { Capsule().stroke(Color.appSecondaryBackground, lineWidth: 1) }
    }

    /// "8", "8.5".
    static func sets(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }
}

/// The week's pushing against its pulling sets; nothing without either.
struct PushPullBalance: View {
    let volume: MuscleVolume

    var body: some View {
        let week = volume.balance, average = volume.averageBalance
        if !week.isEmpty || !average.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Push : pull  \(ratio(week))").font(.subheadline.weight(.semibold)).monospacedDigit()
                    Spacer()
                    Text("4-week average \(ratio(average))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if !week.isEmpty {
                    ProportionBar(segments: [
                        .init(label: "Push", color: Theme.Palette.strength, value: week.push, display: MuscleVolumeChart.sets(week.push)),
                        .init(label: "Pull", color: Theme.Palette.strength.opacity(0.45), value: week.pull,
                              display: MuscleVolumeChart.sets(week.pull)),
                    ])
                } else {
                    Text("No pushing or pulling sets this week yet.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func ratio(_ balance: MuscleVolume.Balance) -> String {
        "\(MuscleVolumeChart.sets(balance.push)) : \(MuscleVolumeChart.sets(balance.pull))"
    }
}
