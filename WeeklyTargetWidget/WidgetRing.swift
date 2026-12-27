import SwiftUI

// MARK: - Widget Ring
//
// A self-contained ring for the widget, adapted from the dashboard's `VolumeRing`
// (Features/Dashboard/DashboardView.swift): background track + a faded dashed
// projection arc continuing past the solid "actual" fill, up to the weekly
// target, with the discipline's SF Symbol centered. The widget extension can't
// reuse the app's `VolumeRing` (different target, and it depends on app-only
// design tokens), so this is the extension's own copy of that geometry.

struct WidgetRing: View {
    let entry: WeeklyTargetSnapshot.Entry
    /// Ring diameter — the medium widget uses a larger ring than the small one.
    var diameter: CGFloat = 54
    var lineWidth: CGFloat = 6
    var showLabels: Bool = true

    // Rings fill against TSS (the dashboard's default metric).
    private var actual: Double { entry.actualTSS }
    private var target: Double { entry.targetTSS }
    private var projected: Double { max(entry.projectedTSS, actual) }

    private func fraction(_ value: Double) -> Double { target > 0 ? min(value / target, 1) : 0 }
    private var realTop: Double { fraction(actual) }
    /// End of the borrowed cross-training-credit segment (real + credit).
    private var creditTop: Double { fraction(actual + entry.creditedTSS) }
    /// End of the projection arc (projected close + its credit).
    private var projTop: Double { fraction(projected + entry.projectedCreditTSS) }
    /// At-risk: even the credited projected close falls short of the weekly target.
    private var fallsShort: Bool { target > 0 && projTop < 0.999 }

    private var color: Color { WidgetRing.sportColor(entry.sport) }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.12), lineWidth: lineWidth)
                if projTop > creditTop {
                    Circle()
                        .trim(from: creditTop, to: projTop)
                        .stroke(color.opacity(0.40),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt, dash: [2, 2]))
                        .rotationEffect(.degrees(-90))
                }
                // Cross-training credit borrowed from another discipline's surplus.
                if creditTop > realTop {
                    Circle()
                        .trim(from: realTop, to: creditTop)
                        .stroke(color.opacity(0.45),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                }
                Circle()
                    .trim(from: 0, to: realTop)
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: entry.iconSystemName)
                    .font(.subheadline)
                    .foregroundStyle(color)
            }
            .frame(width: diameter, height: diameter)

            if showLabels {
                VStack(spacing: 1) {
                    Text(entry.actualSets ?? "\(Int(actual.rounded())) TSS")
                        .font(.caption2.weight(.semibold))
                    if target > 0 {
                        Text("/ \(entry.targetSets ?? "\(Int(target.rounded()))")")
                            .font(.caption2)
                            .foregroundStyle(fallsShort ? .orange : .secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
        }
    }

    /// Maps a `SportFamily` raw value to its accent color — the extension's own
    /// presentation map, matching `SportFamily.color` in the app
    /// (DashboardView.swift).
    static func sportColor(_ sport: String) -> Color {
        switch sport {
        case "swim": return .cyan
        case "bike": return .purple
        case "run":  return .orange
        case "strength": return .green
        default:     return .gray
        }
    }
}
