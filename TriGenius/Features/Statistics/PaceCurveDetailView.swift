import SwiftUI

// MARK: - Pace curve detail
//
// The range's fastest runs per distance: the curve on a log or linear distance axis,
// then every best time as a row that opens the run behind it.

struct PaceCurveDetailView: View {
    @State var range: TimeRange
    @State private var curve: PaceCurve.Curve?
    @State private var scale = CurveScale.log

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if let curve {
                    if curve.points.isEmpty {
                        Text(PaceCurveDetailView.emptyText)
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        PaceCurveChart(points: curve.points, scale: scale, height: 260)
                        SectionHeading("Best times")
                        bestTimes(curve.points)
                    }
                    if !curve.leftOut.isEmpty { leftOutNote(curve.leftOut) }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 260)
                }
                SectionHeading("About the pace curve")
                Text("""
                    The pace curve shows your fastest time over each distance, taken from any part of any run in the selected range: your best 5 km can sit in the middle of a 12 km run. Each distance is its own best, so neighbouring points often come from different runs. The longer the distance, the slower the pace you can hold. Where the curve drops steeply, you have most likely not yet run that distance all-out.

                    It is the pace you actually ran, not adjusted for hills. The clock keeps running when you stop or pause, as in a race, so you can hold the times against your race results.

                    The times are worked out from the speed recorded every second. From 1 km up they are usually within 1–2% of the best times your watch shows. Over 400 m and 800 m they can be further off, because GPS speed is less precise over short stretches.
                    """)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .contentCard()
            }
            .padding(Theme.Spacing.l)
        }
        .background(Color.appBackground)
        .navigationTitle(StatCard.paceCurve.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .rangeBar($range)
        .toolbar {
            SegmentedToolbarItem("Scale", selection: $scale, options: CurveScale.allCases, label: \.label)
        }
        .task(id: range) {
            let loaded = await PaceCurve.load(since: range.start())
            if !Task.isCancelled { curve = loaded }
        }
    }

    static let emptyText = "No runs with GPS in this range."

    private func bestTimes(_ points: [PaceCurve.Point]) -> some View {
        VStack(spacing: 0) {
            ForEach(points) { point in
                if point != points.first { Divider().padding(.leading, Theme.Spacing.l) }
                NavigationLink { WorkoutDetailDestination(id: point.activityId) } label: { row(point) }
                    .buttonStyle(.plain)
            }
        }
        .contentCard(padding: 0)
    }

    private func row(_ point: PaceCurve.Point) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(PaceCurve.distanceLabel(point.meters)).font(.subheadline.weight(.medium))
                Text("\(point.date.formatted(.dateTime.day().month(.abbreviated).year())) · \(point.activityName)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            VStack(alignment: .trailing, spacing: 2) {
                Text(MMSS.elapsed(point.seconds)).font(.subheadline.weight(.semibold))
                Text("\(MMSS.format(point.secondsPerKm)) /km").font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .fixedSize()
            Chevron()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(.rect)
    }

    private func leftOutNote(_ counts: [PaceCurve.LeftOut: Int]) -> some View {
        func runs(_ count: Int) -> String { count == 1 ? "1 run" : "\(count) runs" }
        let reasons = [
            counts[.implausible].map { "\(runs($0)) whose recorded speed doesn't match the recorded distance" },
            counts[.unrecorded].map { "\(runs($0)) without GPS or a recorded speed, such as on a treadmill" },
        ].compactMap { $0 }
        let hint = counts[.unrecorded] == nil ? ""
            : " Older Apple Health runs may get theirs through \u{201C}Re-sync Apple Health\u{201D} in Settings."
        return Text("Not counted: \(reasons.joined(separator: ", and ")).\(hint)")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
