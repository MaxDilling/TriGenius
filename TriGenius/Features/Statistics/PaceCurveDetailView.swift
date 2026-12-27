import SwiftUI

// MARK: - Pace curve detail
//
// The range's fastest runs per distance: the curve on a log or linear distance axis,
// then every best time as a row that opens the run behind it.

extension PaceCurve.Basis {
    static let storageKey = "pace_curve.basis"

    var label: String { self == .gradeAdjusted ? "Grade-adjusted" : "Actual" }
    var shortLabel: String { self == .gradeAdjusted ? "Adjusted" : "Actual" }
}

struct PaceCurveDetailView: View {
    @State var range: TimeRange
    /// Nil until the first one is computed. It stays on screen while the next one loads.
    @State private var curve: PaceCurve.Curve?
    /// What `curve` was computed for.
    @State private var loaded: Shown?
    @AppStorage(PaceCurve.Basis.storageKey) private var basis = PaceCurve.Basis.gradeAdjusted
    @State private var scale = CurveScale.log

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                HStack(spacing: Theme.Spacing.m) {
                    SegmentedPicker("Pace", selection: $basis, options: PaceCurve.Basis.allCases, label: \.label)
                    Spacer(minLength: 0)
                    SegmentedPicker("Scale", selection: $scale, options: CurveScale.allCases, label: \.label)
                }
                if let curve, let loaded {
                    VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                        if curve.points.isEmpty {
                            Text(PaceCurveDetailView.emptyText(curve))
                                .font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            PaceCurveChart(points: curve.points, scale: scale, height: 260)
                        }
                        if !curve.notLoaded.isEmpty { notLoadedCard(curve.notLoaded) }
                        if !curve.points.isEmpty {
                            SectionHeading(loaded.basis == .actual ? "Best times" : "Best times on the flat")
                            bestTimes(curve.points)
                        }
                        if !curve.leftOut.isEmpty { leftOutNote(curve.leftOut) }
                    }
                    // A load long enough to notice shows that these are not the new times yet.
                    .opacity(loaded == shown ? 1 : 0.35)
                    .animation(loaded == shown ? nil : .easeOut(duration: 0.2).delay(0.3), value: loaded == shown)
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 260)
                }
                SectionHeading("About the pace curve")
                Text("""
                    The pace curve shows your fastest time over each distance, taken from any part of any run in the selected range: your best 5 km can sit in the middle of a 12 km run. Each distance is its own best, so neighbouring points often come from different runs. The longer the distance, the slower the pace you can hold. Where the curve drops steeply, you have most likely not yet run that distance all-out.

                    Grade-adjusted times are what the same effort would have been on the flat: a climb counts for more than the distance you covered, a gentle descent for less. That makes hilly and flat runs comparable. They are calculated from the elevation your watch recorded, so they are estimates. Under Actual you see the times you really ran.

                    The clock keeps running when you stop or pause, as in a race, so you can hold the actual times against your race results.

                    The actual times come from the distance your watch recorded along the way, so they should match its own best times to within a second or so. Over 400 m and 800 m they are less certain, because GPS is less precise over short stretches.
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
        .rangeMenu($range)
        .task(id: shown) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in Task { await load() } }
    }

    private struct Shown: Equatable {
        let range: TimeRange, basis: PaceCurve.Basis
    }

    private var shown: Shown { Shown(range: range, basis: basis) }

    private func load() async {
        let requested = shown, store = TrainingDataStore.shared
        let new = basis == .actual ? store.paceCurve(from: range.start(), to: .now)
            : await store.gradeAdjustedPaceCurve(from: range.start(), to: .now)
        if !Task.isCancelled, requested == shown { (curve, loaded) = (new, requested) }
    }

    static func emptyText(_ curve: PaceCurve.Curve) -> String {
        curve.notLoaded.isEmpty ? "No runs with \(curve.leftOut[.noElevation] == nil ? "GPS" : "an elevation profile") in this range."
            : "The best times of your runs in this range are not loaded yet."
    }

    static func runs(_ count: Int) -> String { count == 1 ? "1 run" : "\(count) runs" }

    /// What is still missing from the curve and what brings it.
    private func notLoadedCard(_ counts: [DataSource: Int]) -> some View {
        let sync = DataSyncCoordinator.shared.progress
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Label("Best times may still improve", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                .font(.subheadline.weight(.semibold))
            if let count = counts[.garmin] {
                if let sync, sync.source == .garmin, sync.total > 0 {
                    ProgressView(value: Double(sync.done), total: Double(sync.total)) {
                        Text("\(Self.runs(count)) from Garmin not loaded yet. Syncing workout \(min(sync.done + 1, sync.total)) of \(sync.total)…")
                    }
                } else {
                    Text("\(Self.runs(count)) from Garmin not loaded yet, coming with the next sync.")
                }
            }
            if let count = counts[.appleHealth] {
                Text("\(Self.runs(count)) from Apple Health not loaded yet. Use \u{201C}Re-sync Apple Health\u{201D} in Settings.")
            }
        }
        .font(.footnote).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard()
    }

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
        let reasons = [
            counts[.implausible].map { "\(Self.runs($0)) with a stretch faster than the world record" },
            counts[.unrecorded].map { "\(Self.runs($0)) without GPS or a recorded distance, such as on a treadmill" },
            counts[.noElevation].map { "\(Self.runs($0)) without a stored elevation profile" },
        ].compactMap { $0 }
        return Text("Not counted: \(reasons.formatted(.list(type: .and).locale(Locale(identifier: "en")))).")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
