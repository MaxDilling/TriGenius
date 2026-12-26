import SwiftUI

// MARK: - Fitness card
//
// The Fitness tile of an athlete who also trains strength: the total, the two parts it
// is the sum of always beside it, and both stacked from zero so the top edge is Fitness
// and a shrinking endurance part shows under a growing strength part.

struct FitnessCard: View {
    let title: String
    let result: PMCResult
    let range: TimeRange
    let delta: Int

    @State private var hoverDate: Date?

    /// Holds what keeps the strength in one line.
    static let minWidth: CGFloat = 320

    var body: some View {
        let points = result.points.filter { range.contains($0.date) }
        if let latest = points.last {
            let hovered = hoverDate.flatMap { date in points.first { $0.date == date } }
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                    CardHeader(title: title, color: Theme.Palette.fitness, date: hovered?.date)
                    let shown = (hovered ?? latest).shown(\.ctl)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .lastTextBaseline, spacing: Theme.Spacing.xl) {
                            total(shown.total, showsDelta: hovered == nil)
                            Spacer(minLength: 0)
                            FitnessParts(endurance: shown.endurance, strength: shown.strength)
                        }
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            total(shown.total, showsDelta: hovered == nil)
                            FitnessParts(endurance: shown.endurance, strength: shown.strength)
                        }
                    }
                    if let hold = WeeklyHold(result) {
                        Text(hold.strengthLine).font(.caption).foregroundStyle(.secondary)
                    }
                    StrengthSourceNote(result: result)
                }
                .padding([.top, .horizontal], Theme.Spacing.l)
                stack(points, hovered: hovered).frame(minHeight: 84, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .cardSurface(padding: 0)
            .clipShape(.rect(cornerRadius: Theme.Radius.l, style: .continuous))
        }
    }

    private func total(_ value: Int, showsDelta: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Text("\(value)").font(.largeTitle.bold()).monospacedDigit()
            if delta != 0 {
                HStack(spacing: 1) {
                    Image(systemName: delta > 0 ? "arrow.up" : "arrow.down")
                    Text("\(abs(delta))")
                }
                .font(.caption2).foregroundStyle(Theme.Palette.fitness)
                .opacity(showsDelta ? 1 : 0)
            }
        }
        .fixedSize()
    }

    @ViewBuilder
    private func stack(_ points: [PMCPoint], hovered: PMCPoint?) -> some View {
        if let first = points.first?.date, let last = points.last?.date, last > first {
            let span = last.timeIntervalSince(first)
            let top = max((points.map(\.ctl).max() ?? 0) * 1.1, 1)
            let unit = { (p: PMCPoint, value: Double) in CGPoint(x: p.date.timeIntervalSince(first) / span, y: value / top) }
            let endurance = points.map { unit($0, $0.endurance.ctl) }
            let total = points.map { unit($0, $0.ctl) }
            ZStack {
                SparkPath(points: endurance, fillTo: 0).fill(Theme.Palette.fitness.opacity(0.22))
                SparkPath(points: total + endurance.reversed()).fill(Theme.Palette.strength.opacity(0.5))
                SparkPath(points: endurance)
                    .stroke(Color.appSecondaryBackground, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                SparkPath(points: total)
                    .stroke(Theme.Palette.fitness, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                if let hovered {
                    let at = unit(hovered, hovered.ctl)
                    SparkPath(points: [CGPoint(x: at.x, y: 0), CGPoint(x: at.x, y: 1)])
                        .stroke(.secondary.opacity(0.6), lineWidth: 1)
                    SparkDot(at: at).fill(Theme.Palette.fitness)
                }
            }
            .horizontalScrubbing(Binding(
                get: { hoverDate.map { $0.timeIntervalSince(first) / span } },
                set: { fraction in
                    let date = fraction.flatMap { fraction in
                        let target = first.addingTimeInterval(fraction * span)
                        return points.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }?.date
                    }
                    if date != hoverDate { hoverDate = date }
                }
            ), touch: false)
        }
    }
}

/// "● Endurance 50   ● Strength 14": the two parts of a total, in their stack colours.
struct FitnessParts: View {
    let endurance: Int
    let strength: Int

    var body: some View {
        HStack(spacing: Theme.Spacing.l) {
            part("Endurance", endurance, Theme.Palette.fitness)
            part("Strength", strength, Theme.Palette.strength)
        }
        .fixedSize()
    }

    private func part(_ label: String, _ value: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Spacing.xs) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(value)").font(.title3.weight(.semibold)).monospacedDigit()
        }
    }
}

/// Names the part of today's strength that rests on heart rate; nothing without any.
struct StrengthSourceNote: View {
    let result: PMCResult

    var body: some View {
        let points = result.strengthFromHeartRate
        if points > 0 {
            Text("\(points) of today's strength from heart rate, without recorded sets")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Holding it

/// What is left of this week's training for each part of Fitness to end the week where
/// it began.
struct WeeklyHoldCard: View {
    let hold: WeeklyHold

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            row("Endurance", Theme.Palette.fitness, done: hold.done.tss, needed: hold.needed.tss, missing: hold.missingTSS,
                detail: "\(Int(hold.done.tss.rounded())) of \(Int(hold.needed.tss.rounded(.up))) TSS")
            row("Strength", Theme.Palette.strength, done: hold.done.strength, needed: hold.needed.strength,
                missing: hold.missingSets, detail: hold.strengthDetail)
        }
        .cardTitle("Hold your Fitness") {
            Text("This week").font(.subheadline).foregroundStyle(.secondary)
        }
        .contentCard()
    }

    private func row(_ label: String, _ color: Color, done: Double, needed: Double, missing: Int, detail: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(label).font(.subheadline.weight(.semibold))
                Spacer()
                Text(missing == 0 ? "Held" : "\(missing) more")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(color.opacity(0.18))
                    Capsule().fill(color)
                        .frame(width: geo.size.width * (needed > 0 ? min(1, done / needed) : 1))
                }
            }
            .frame(height: 8)
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
