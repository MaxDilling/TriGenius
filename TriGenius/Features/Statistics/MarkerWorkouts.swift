import SwiftUI

// MARK: - What moved a performance marker
//
// `PerformanceHistory.moves` on screen, from both ends: a marker's detail page lists the
// workouts that moved it, a workout's page the markers it moved.

/// One workout's move of a marker, with the workout as a row shows it.
struct MarkerWorkout: Identifiable {
    let move: MarkerMove
    let item: ActivityListItem
    var id: String { move.id }

    /// How far it moved the marker; the workout behind a first value leads.
    var size: Double { move.before.map { abs(move.after - $0) } ?? .infinity }

    /// Every workout that moved `metric` by an amount that reads as a change.
    @MainActor
    static func load(_ metric: PerformanceMetric) async -> [MarkerWorkout] {
        let store = TrainingDataStore.shared
        let moves = await store.markerMoves(metric.key).filter { $0.before == nil || metric.change($0) != nil }
        guard !moves.isEmpty else { return [] }
        let items = Dictionary(store.activityListItems(ids: moves.map(\.activityID)).map { ($0.id, $0) }) { a, _ in a }
        return moves.compactMap { move in items[move.activityID].map { MarkerWorkout(move: move, item: $0) } }
    }
}

/// "+0.4" in the colour of an improvement or a decline, or the value a workout set.
struct MarkerChange: View {
    let metric: PerformanceMetric
    let move: MarkerMove

    var body: some View {
        Group {
            if let change = metric.change(move) {
                Text(change.text)
                    .foregroundStyle(change.color)
            } else {
                Text("Set to ~\(metric.format(move.after))").foregroundStyle(.secondary)
            }
        }
        .fontWeight(.semibold).monospacedDigit()
        .fixedSize()
    }
}

// MARK: - Marker page

/// The workouts behind an estimated marker's curve, newest first; collapsed, only those
/// that moved it most.
struct MarkerWorkoutsSection: View {
    let metric: PerformanceMetric
    /// The largest move first; nil while they are being worked out.
    let workouts: [MarkerWorkout]?
    @Binding var showsAll: Bool

    private static let collapsedCount = 5

    /// Not for the sake of one or two rows.
    private static func collapses(_ workouts: [MarkerWorkout]) -> Bool { workouts.count > collapsedCount + 2 }

    static func listed(_ workouts: [MarkerWorkout], all: Bool) -> [MarkerWorkout] {
        (all || !collapses(workouts) ? workouts : Array(workouts.prefix(collapsedCount)))
            .sorted { $0.move.date > $1.move.date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading("What moved it")
            if let workouts {
                if workouts.isEmpty {
                    Text("No single workout moved it noticeably in this period.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .contentCard()
                } else {
                    list(workouts)
                }
                Text(!showsAll && Self.collapses(workouts) ? "The \(Self.collapsedCount) that moved it most, newest first. \(note)" : note)
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().frame(maxWidth: .infinity).contentCard()
            }
        }
    }

    private func list(_ workouts: [MarkerWorkout]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(Self.listed(workouts, all: showsAll).enumerated()), id: \.element.id) { index, workout in
                if index > 0 { Divider().padding(.leading, Theme.Spacing.l) }
                NavigationLink { WorkoutDetailDestination(id: workout.item.id) } label: { row(workout) }
                    .buttonStyle(.plain)
            }
            if Self.collapses(workouts) {
                Divider().padding(.leading, Theme.Spacing.l)
                Button {
                    withAnimation(.snappy) { showsAll.toggle() }
                } label: {
                    Text(showsAll ? "Show fewer" : "Show all \(workouts.count)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.m)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .contentCard(padding: 0)
    }

    private func row(_ workout: MarkerWorkout) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.item.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(workout.item.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year()))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Spacing.s)
            MarkerChange(metric: metric, move: workout.move).font(.subheadline)
            Chevron()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(.rect)
    }

    /// What the figures are, and what else moves the curve that no workout did.
    private var note: String {
        switch metric.key {
        case "vo2max_running", "lactate_threshold_speed":
            "What each run changed in the calculation. The curve takes a run in gradually, over the days after it. Time without training \(metric.paceDistanceM == nil ? "lowers" : "slows") it too, which no workout is listed for."
        case "lactate_threshold_hr", "lactate_threshold_hr_cycling":
            "What each hard effort changed on its own day. With enough hard efforts on record the value moves at most 1 bpm a month, so it keeps following them long after. Older efforts count less and less, which moves it too."
        case "vo2max_cycling":
            "What each ride changed in the calculation. Time without training lowers it too, which no workout is listed for."
        default:
            "What each ride changed in the calculation, through the VO₂max and the hard efforts it showed. Time without training, a new weight and rides dropping out after a year move it too, which no workout is listed for."
        }
    }
}

// MARK: - Workout page

/// The markers one workout moved noticeably, each leading to the marker's page.
struct WorkoutMarkersCard: View {
    struct Row: Identifiable {
        let metric: PerformanceMetric
        let move: MarkerMove
        var id: String { metric.key }
    }

    let rows: [Row]
    let date: Date

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                NavigationLink {
                    MetricDetailDestination(metric: row.metric, range: .reaching(date))
                } label: {
                    HStack(spacing: Theme.Spacing.s) {
                        Text(row.metric.title)
                        Spacer(minLength: Theme.Spacing.s)
                        MarkerChange(metric: row.metric, move: row.move)
                        Chevron()
                    }
                    .font(.subheadline)
                    .padding(.vertical, Theme.Spacing.s)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .cardTitle("What it moved")
        .contentCard()
    }

    /// In the catalog's order. Only single-sport rides and runs are evidence.
    @MainActor
    static func rows(for record: WorkoutRecord) async -> [Row] {
        guard [.bike, .run].contains(SportFamily(sportKey: record.sport)) else { return [] }
        let moves = await TrainingDataStore.shared.markerMoves(ofActivity: record.id)
        return PerformanceMetric.all.compactMap { metric in
            moves[metric.key].flatMap { metric.isNoticeable($0) ? Row(metric: metric, move: $0) : nil }
        }
    }
}

/// A marker's detail page, its history loaded when it is opened, at the shortest range
/// that shows `date`.
struct MetricDetailDestination: View {
    let metric: PerformanceMetric
    let range: TimeRange
    @State private var points: [MetricPoint]?

    var body: some View {
        if let points {
            MetricDetailView(metric: metric, points: points, range: range)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.appBackground)
                .navigationTitle(metric.title)
                .task { points = await TrainingDataStore.shared.metricHistory(metric.key) }
        }
    }
}
