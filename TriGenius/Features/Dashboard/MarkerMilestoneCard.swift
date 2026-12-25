import SwiftUI

// MARK: - Marker milestone card
//
// The small moment when a performance marker has improved (`MarkerMilestoneStore`): under
// the dashboard's header, a ring closes around the sport while the value counts up to its
// new figure. It plays once, when the athlete can see it, then stays as a plain row that
// leads to the marker's page.

struct MarkerMilestoneCard: View {
    /// The largest improvement first; it alone gets the moment.
    let milestones: [MarkerMilestone]
    let hasPlayed: Bool
    /// Whether the dashboard is in front of the athlete.
    let isOnScreen: Bool
    let onPlayed: () -> Void
    let onOpen: (MarkerMilestone) -> Void

    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(milestones.enumerated()), id: \.element.id) { index, milestone in
                if let metric = PerformanceMetric.metric(for: milestone.key) {
                    if index > 0 { Divider().padding(.leading, Theme.Spacing.l) }
                    Button { onOpen(milestone) } label: {
                        if index == 0 {
                            MilestoneMoment(milestone: milestone, metric: metric, hasPlayed: hasPlayed,
                                            plays: isOnScreen && isVisible, onPlayed: onPlayed)
                        } else {
                            row(milestone, metric)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .contentCard(padding: 0)
        .onScrollVisibilityChange(threshold: 0.8) { isVisible = $0 }
    }

    private func row(_ milestone: MarkerMilestone, _ metric: PerformanceMetric) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(milestone.headline(metric)).font(.subheadline.weight(.medium))
            Spacer(minLength: Theme.Spacing.s)
            MilestoneValues(milestone: milestone, metric: metric, shown: milestone.to)
                .font(.subheadline.weight(.semibold))
            Chevron()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(.rect)
    }
}

/// The lead improvement: ring, headline, counting value and what is behind it.
private struct MilestoneMoment: View {
    let milestone: MarkerMilestone
    let metric: PerformanceMetric
    let hasPlayed: Bool
    let plays: Bool
    let onPlayed: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ring = 0.0
    @State private var shown: Double?
    @State private var closed = false

    private static let duration = 1.1

    var body: some View {
        HStack(spacing: Theme.Spacing.l) {
            disc
            VStack(alignment: .leading, spacing: 2) {
                Text(milestone.headline(metric)).font(.headline)
                MilestoneValues(milestone: milestone, metric: metric,
                                shown: hasPlayed ? milestone.to : shown)
                    .font(.title2.bold())
                Text(origin).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Chevron()
        }
        .padding(Theme.Spacing.l)
        .contentShape(.rect)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: closed) { _, closed in closed }
        // The task restarts when the dashboard comes to the front, and a moment cut short
        // plays again from the start.
        .task(id: plays && !hasPlayed) {
            if plays, !hasPlayed { await play() }
        }
    }

    private var disc: some View {
        let progress = hasPlayed ? 1 : ring
        return ZStack {
            Circle().fill(metric.accent.opacity(0.25))
            Circle().inset(by: 2.5)
                .trim(from: 0, to: progress)
                .stroke(metric.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(progress > 0 ? 1 : 0)
            Image(systemName: family.icon)
                .font(.title3.weight(.semibold))
                .foregroundStyle(metric.accent)
                .symbolEffect(.bounce, value: closed)
        }
        .frame(width: 56, height: 56)
        .background {
            if !hasPlayed { Wave(progress: closed ? 1 : 0, color: metric.accent) }
        }
    }

    private var family: SportFamily {
        switch metric.key {
        case "swim_css_speed": .swim
        case "vo2max_running", "running_ftp", "lactate_threshold_speed": .run
        default: .bike
        }
    }

    private var origin: String {
        milestone.workout.map { "Biggest push: \($0)" }
            ?? "Since \(milestone.since.formatted(.dateTime.day().month(.abbreviated)))"
    }

    private func play() async {
        ring = 0
        shown = nil
        closed = false
        do {
            try await Task.sleep(for: .seconds(0.4))
            if reduceMotion {
                withAnimation(.easeInOut(duration: 0.3)) {
                    ring = 1
                    shown = milestone.to
                }
            } else {
                withAnimation(.timingCurve(0.45, 0, 0.2, 1, duration: Self.duration)) { ring = 1 }
                let values = milestone.countUp(metric)
                for value in values {
                    try await Task.sleep(for: .seconds(Self.duration * 0.85 / Double(values.count)))
                    withAnimation(.snappy(duration: 0.25)) { shown = value }
                }
                try await Task.sleep(for: .seconds(Self.duration * 0.15))
                withAnimation(.easeOut(duration: 0.6)) { closed = true }
                try await Task.sleep(for: .seconds(0.6))
            }
            onPlayed()
        } catch {}
    }
}

/// The one ripple that leaves the ring as it closes.
private struct Wave: View, Animatable {
    var progress: Double
    let color: Color

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Circle().stroke(color, lineWidth: 2)
            .scaleEffect(1 + 0.45 * progress)
            .opacity(progress > 0 ? 0.7 * (1 - progress) : 0)
    }
}

/// "4:50 → 4:40 /km", the new value rolling while it counts.
private struct MilestoneValues: View {
    let milestone: MarkerMilestone
    let metric: PerformanceMetric
    /// Nil until the count starts: the old value stands alone.
    let shown: Double?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
            Text(text(milestone.from)).foregroundStyle(shown == nil ? .primary : .secondary)
            Group {
                Image(systemName: "arrow.right").imageScale(.small).foregroundStyle(.secondary)
                    .fontWeight(.semibold)
                Text(text(shown ?? milestone.from)).contentTransition(.numericText(value: shown ?? milestone.from))
                Text(metric.unit).font(.caption).foregroundStyle(.secondary)
            }
            .opacity(shown == nil ? 0 : 1)
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }

    private func text(_ value: Double) -> String { (milestone.isEstimate ? "~" : "") + metric.format(value) }
}

private extension MarkerMilestone {
    func headline(_ metric: PerformanceMetric) -> String {
        "\(metric.paceDistanceM == nil ? "Higher" : "Faster") \(metric.title)"
    }

    /// The figures the value passes on its way up, each shown differently, ending on `to`.
    func countUp(_ metric: PerformanceMetric) -> [Double] {
        let frames = 10
        return (1 ... frames).map { from + (to - from) * Double($0) / Double(frames) }
            .reduce(into: []) { out, value in
                if metric.format(value) == metric.format(out.last ?? from) {
                    if !out.isEmpty { out[out.count - 1] = value }
                } else {
                    out.append(value)
                }
            }
    }
}
