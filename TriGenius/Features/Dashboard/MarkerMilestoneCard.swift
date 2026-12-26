import SwiftUI

// MARK: - Marker milestone card
//
// What stays of a `MilestoneCelebration` for the rest of the day, under the dashboard's
// header: each improved marker as a row that leads to its page.

struct MarkerMilestoneCard: View {
    /// The largest improvement first.
    let milestones: [MarkerMilestone]
    let onOpen: (MarkerMilestone) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(milestones.enumerated()), id: \.element.id) { index, milestone in
                if let metric = PerformanceMetric.metric(for: milestone.key) {
                    if index > 0 { Divider().padding(.leading, Theme.Spacing.l) }
                    Button { onOpen(milestone) } label: {
                        if index == 0 { lead(milestone, metric) } else { MilestoneRow(milestone: milestone, metric: metric) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .contentCard(padding: 0)
    }

    private func lead(_ milestone: MarkerMilestone, _ metric: PerformanceMetric) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            Image(systemName: milestone.family.icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(metric.accent)
                .frame(width: 56, height: 56)
                .background(metric.accent.opacity(0.25), in: .circle)
                .overlay { Circle().strokeBorder(metric.accent, lineWidth: 5) }
            VStack(alignment: .leading, spacing: 2) {
                Text(milestone.headline(metric)).font(.headline)
                ChangeValues(from: milestone.from, to: milestone.to, metric: metric).font(.title2.bold())
                Text(milestone.cause).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Chevron()
        }
        .padding(Theme.Spacing.l)
        .contentShape(.rect)
    }
}

/// One improvement on a line.
struct MilestoneRow: View {
    let milestone: MarkerMilestone
    let metric: PerformanceMetric

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(milestone.headline(metric)).font(.subheadline.weight(.medium))
            Spacer(minLength: Theme.Spacing.s)
            ChangeValues(from: milestone.from, to: milestone.to, metric: metric).font(.subheadline.weight(.semibold))
            Chevron()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(.rect)
    }
}

/// "4:50 → 4:40 /km"; without a `from` only the value.
struct ChangeValues: View {
    let from: String?
    let to: String
    let unit: String

    init(from: String?, to: String, unit: String) { (self.from, self.to, self.unit) = (from, to, unit) }

    init(from: Double? = nil, to: Double, metric: PerformanceMetric) {
        self.init(from: from.map(metric.format), to: metric.format(to), unit: metric.unit)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
            if let from {
                Text(from).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").imageScale(.small).foregroundStyle(.secondary).fontWeight(.semibold)
            }
            Text(to)
            if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(.secondary) }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
}
