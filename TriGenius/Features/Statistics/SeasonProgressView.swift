import SwiftUI
import Charts

// MARK: - Season progress
//
// A calendar year in four answers: what the athlete did, what they can do, how they move,
// and what it cost. Facts from `Analytics/SeasonProgress.swift`, declines worded like improvements.

extension SeasonComparison {
    /// Resolved once per store state: the dashboard, Statistics and the season page show the same.
    @MainActor
    static func current(year: Int, today: Date = .now) -> SeasonComparison {
        let store = TrainingDataStore.shared, state = store.state(on: today)
        let season = Season(year: year, today: today)
        if let built = store.builtSeason, built.state == state, built.comparison.season == season { return built.comparison }
        let perf = Perf.begin("SeasonComparison.current"); defer { Perf.end(perf) }
        let comparison = SeasonComparison(store.activityListItems(since: season.previous().start), season: season,
                                          firstWorkout: store.firstWorkoutDate, today: today)
        store.builtSeason = (state, comparison)
        return comparison
    }

    /// "15:28h more": how a total compares with the year before, nil where both read the same.
    static func difference(_ value: Double, _ before: Double, _ format: (Double) -> String) -> String? {
        format(value) == format(before) ? nil : "\(format(abs(value - before))) \(value > before ? "more" : "less")"
    }

    /// The year before, cut to the days this season has had.
    var previousName: String {
        season.isRunning ? "by this day in \(String(season.year - 1))" : "in \(String(season.year - 1))"
    }
}

private extension Season {
    var isRunning: Bool { Calendar.current.component(.year, from: .now) == year }
}

private extension SeasonTechnique.Figure {
    var title: String {
        switch self {
        case .metresPerBeat: "Distance per heartbeat"
        case .groundContact: "Ground contact time"
        case .verticalRatio: "Vertical ratio"
        case .strideLength: "Stride length"
        case .swolf: "SWOLF"
        }
    }

    var unit: String {
        switch self {
        case .metresPerBeat, .strideLength: "m"
        case .groundContact: "ms"
        case .verticalRatio: "%"
        case .swolf: ""
        }
    }

    func format(_ value: Double) -> String {
        switch self {
        case .metresPerBeat: String(format: "%.2f", value)
        case .strideLength: String(format: "%.2f", value / 100)
        case .verticalRatio: String(format: "%.1f", value)
        case .groundContact, .swolf: String(format: "%.0f", value)
        }
    }
}

// MARK: - Statistics card

/// The running season's hours adding up, over the year before to the same day.
struct SeasonTile: View {
    let comparison: SeasonComparison

    var body: some View {
        let volume = comparison.volume, last = volume.days.last?.date ?? .distantPast
        NavigationLink { SeasonProgressView() } label: {
            SummaryTile(title: "\(String(comparison.season.year)) so far", color: Theme.Palette.fitness,
                        value: durationHM(volume.minutes),
                        delta: comparison.previous.flatMap { delta(volume.minutes - $0.minutes) },
                        status: "\(volume.workouts) \(volume.workouts == 1 ? "workout" : "workouts")",
                        series: Self.series(volume.days),
                        reference: Self.series(comparison.previousDays.filter { $0.date <= last })) {
                durationHM($0.value * 60)
            }
        }
        .buttonStyle(.plain)
    }

    private func delta(_ minutes: Double) -> SummaryTile.Delta? {
        let hours = Int((abs(minutes) / 60).rounded())
        return hours == 0 ? nil : .init(value: "\(hours)\u{00A0}h", isRise: minutes > 0, color: Theme.Palette.fitness)
    }

    private static func series(_ days: [SeasonVolume.Day]) -> [MetricPoint] {
        days.map { MetricPoint(date: $0.date, value: $0.hours) }
    }
}

/// The hours as the headline, and how they compare.
private struct SeasonHours: View {
    let comparison: SeasonComparison

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                Text(durationHM(comparison.volume.minutes)).font(.title.bold()).monospacedDigit()
                Text("in \(comparison.volume.workouts) \(comparison.volume.workouts == 1 ? "workout" : "workouts")")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let previous = comparison.previous {
                Text(SeasonComparison.difference(comparison.volume.minutes, previous.minutes, durationHM)
                        .map { "\($0) than \(comparison.previousName)" }
                     ?? "As much as \(comparison.previousName)")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What the page adds up over the year. `unit` is the load's (`SeasonComparison.loadUnit`).
private enum SeasonMetric: CaseIterable {
    case hours, load

    func title(unit: String) -> String { self == .hours ? "Hours" : unit == "TSS" ? unit : unit.capitalized }

    func label(_ value: Double, unit: String) -> String {
        self == .hours ? durationHM(value * 60) : "\(Int(value.rounded()).formatted()) \(unit)"
    }

    func axisLabel(_ value: Double) -> String { self == .hours ? "\(value.formatted()) h" : value.formatted() }
}

/// The metric adding up over the year, the year before as a grey line behind it where
/// the two compare.
private struct SeasonChart: View {
    let comparison: SeasonComparison
    let metric: SeasonMetric
    @State private var scrubDate: Date?

    private var domain: ClosedRange<Date> {
        let start = comparison.season.start
        return start...(Calendar.current.date(byAdding: .year, value: 1, to: start) ?? comparison.season.end)
    }

    private var days: [SeasonVolume.Day] { comparison.volume.days }
    private var previousDays: [SeasonVolume.Day] {
        metric == .hours || comparison.hasComparableLoad ? comparison.previousDays : []
    }

    var body: some View {
        Chart {
            LinePlot(previousDays, x: .value("Date", \.date), y: .value("Before", valuePath),
                     series: .value("Series", "Before"))
                .foregroundStyle(Theme.Palette.plan.opacity(0.45))
                .lineStyle(StrokeStyle(lineWidth: 3))
            LinePlot(days, x: .value("Date", \.date), y: .value(metric.title(unit: comparison.loadUnit), valuePath),
                     series: .value("Series", "Season"))
                .foregroundStyle(Theme.Palette.fitness)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
            if let day = scrubDate {
                RuleMark(x: .value("Scrub", day))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 0,
                                overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) { tooltip(day) }
            }
        }
        .chartXScale(domain: domain)
        .chartXAxis {
            AxisMarks(values: .stride(by: .month, count: 3)) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.month(.abbreviated))
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel { if let value = value.as(Double.self) { Text(metric.axisLabel(value)) } }
            }
        }
        .frame(height: 180)
        .chartScrubbing($scrubDate) { date in
            let day = Calendar.current.startOfDay(for: date)
            return value(days, day) ?? value(previousDays, day) == nil ? nil : day
        }
    }

    private var valuePath: KeyPath<SeasonVolume.Day, Double> { metric == .hours ? \.hours : \.points }

    private func value(_ days: [SeasonVolume.Day], _ day: Date) -> Double? {
        days.first { $0.date == day }?[keyPath: valuePath]
    }

    private func tooltip(_ day: Date) -> ChartTooltip {
        let year = comparison.season.year
        let lines = [(year, days, Theme.Palette.fitness), (year - 1, previousDays, Theme.Palette.plan)]
        return ChartTooltip(title: day.formatted(.dateTime.day().month(.abbreviated)), rows: lines.compactMap { year, days, color in
            value(days, day).map { .init(color: color, label: String(year), value: metric.label($0, unit: comparison.loadUnit)) }
        })
    }
}

/// The season's hours or load adding up, each beside the year before. The load is scored with the thresholds of its day, then both years with those the athlete has now.
private struct SeasonDoneCard: View {
    let comparison: SeasonComparison
    /// Nil without a year before, or while it is being computed.
    let rescore: SeasonRescore?
    let metric: SeasonMetric

    var body: some View {
        let load = comparison.volume.load, previous = comparison.previous?.load
        let isComparable = comparison.hasComparableLoad
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if metric == .hours {
                SeasonHours(comparison: comparison)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(format(load.points)).font(.title.bold()).monospacedDigit()
                    if let previous, isComparable { difference(load, previous) }
                }
            }
            SeasonChart(comparison: comparison, metric: metric)
            if metric == .hours ? comparison.previous != nil : isComparable {
                HStack(spacing: Theme.Spacing.l) {
                    legend(comparison.season.year, Theme.Palette.fitness)
                    legend(comparison.season.year - 1, Theme.Palette.plan.opacity(0.6))
                }
            }
            if metric == .load {
                gaps(load, previous, "has no \(comparison.loadUnit)")
                if isComparable, let rescore {
                    Divider()
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        HStack {
                            Text("With today's thresholds").font(.subheadline.weight(.semibold))
                            Spacer()
                            InfoButton("The fitter you are, the less TSS the same workout gives. Here both years are scored with your thresholds of today, so the same work counts the same. Strength points don't depend on a threshold.")
                        }
                        if rescore.load.isComparable(with: rescore.previous) {
                            difference(rescore.load, rescore.previous)
                            bars(rescore.load, rescore.previous)
                        }
                        gaps(rescore.load, rescore.previous, "can't be scored again")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard()
    }

    private func legend(_ year: Int, _ color: Color) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Capsule().fill(color).frame(width: 14, height: 4)
            Text(String(year)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func format(_ points: Double) -> String { SeasonMetric.load.label(points, unit: comparison.loadUnit) }

    /// What the totals miss: "9 % of the training time in 2026 has no TSS and is left out."
    @ViewBuilder private func gaps(_ load: SeasonLoad, _ previous: SeasonLoad?, _ reason: String) -> some View {
        let year = comparison.season.year
        let missing = [(year, load)] + (previous.map { [(year - 1, $0)] } ?? [])
        let parts = missing.compactMap { year, load -> String? in
            let percent = Int(((1 - load.coverage) * 100).rounded())
            return percent > 0 ? "\(percent)\u{00A0}% of the training time in \(String(year))" : nil
        }
        if !parts.isEmpty {
            let isTooMuch = previous.map { !load.isComparable(with: $0) } ?? false
            footnote("\(parts.joined(separator: " and ")) \(reason)\(isTooMuch ? ", too much to compare the years" : " and is left out").")
        }
    }

    private func difference(_ load: SeasonLoad, _ previous: SeasonLoad) -> some View {
        Text(SeasonComparison.difference(load.points, previous.points, format)
                .map { "\($0) than \(comparison.previousName)" } ?? "As much as \(comparison.previousName)")
            .font(.subheadline).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func bars(_ load: SeasonLoad, _ previous: SeasonLoad) -> some View {
        Grid(alignment: .leading, horizontalSpacing: Theme.Spacing.s, verticalSpacing: Theme.Spacing.xs) {
            bar(comparison.season.year, load, Theme.Palette.fitness, of: max(load.points, previous.points))
            bar(comparison.season.year - 1, previous, Theme.Palette.plan.opacity(0.45), of: max(load.points, previous.points))
        }
    }

    private func bar(_ year: Int, _ load: SeasonLoad, _ color: Color, of most: Double) -> some View {
        GridRow {
            Text(String(year)).font(.caption).foregroundStyle(.secondary)
            GeometryReader { proxy in
                Capsule().fill(color).frame(width: most > 0 ? proxy.size.width * load.points / most : 0)
            }
            .frame(height: 10)
            Text(Int(load.points.rounded()).formatted()).font(.subheadline.weight(.semibold))
                .gridColumnAlignment(.trailing)
        }
        .monospacedDigit()
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Page

struct SeasonProgressView: View {
    @Environment(CoachRouter.self) private var router
    @State private var year: Int
    @State private var years: [Int] = []
    @State private var comparison: SeasonComparison?
    @State private var rescore: SeasonRescore?
    @State private var technique: SeasonTechnique?
    @State private var signals: [SeasonSignal] = []
    @State private var metric = SeasonMetric.hours
    /// Nil while they are being computed.
    @State private var markers: [SeasonMarker]?

    /// Opens on `year`, else on the running one.
    init(year: Int? = nil) {
        _year = State(initialValue: year ?? Calendar.current.component(.year, from: .now))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                if let comparison {
                    if comparison.volume.workouts == 0 {
                        Text("No completed workouts in \(String(year)).")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentCard()
                    } else {
                        YearStoryCard(year: year)
                        did(comparison)
                    }
                    canDo(comparison.season)
                    if let technique { howYouMove(technique) }
                    if comparison.volume.workouts > 0 || !signals.isEmpty { cost(comparison) }
                }
            }
            .padding(Theme.Spacing.l)
        }
        .background(Color.appBackground)
        .navigationTitle("Season")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if years.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Picker("Season", selection: $year) {
                        ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
            }
        }
        .task(id: year) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in
            Task { await load() }
        }
    }

    private func load() async {
        let store = TrainingDataStore.shared
        let year = year
        years = Season.all(firstWorkout: store.firstWorkoutDate, today: .now).map(\.year)
        let new = SeasonComparison.current(year: year)
        if comparison?.season.year != year { (markers, rescore, technique) = (nil, nil, nil) }
        comparison = new
        signals = PerformanceMetric.all.filter { $0.group == .recovery || $0.key == "weight_kg" }.compactMap { metric in
            SeasonSignal(metric.key, points: store.storedHistory(metric.key, since: new.season.start),
                         season: new.season, minChange: metric.minDelta)
        }
        let history = store.performanceHistory()
        let hasPrevious = new.previous != nil
        let workouts = store.seasonWorkouts(since: hasPrevious ? new.season.previous().start : new.season.start)
        // The CP posterior behind the cycling markers and thresholds takes too long for the
        // main actor, as does reading the details of two seasons.
        async let read = Task.detached(priority: .userInitiated) {
            let perf = Perf.begin("SeasonWorkouts.read"); defer { Perf.end(perf) }
            return (hasPrevious ? SeasonRescore(workouts, season: new.season, snapshot: history.snapshot(asOf: .now, resolving: nil)) : nil,
                    SeasonTechnique(workouts, season: new.season))
        }.value
        let found = await Task.detached(priority: .userInitiated) {
            let perf = Perf.begin("SeasonMarker.all"); defer { Perf.end(perf) }
            return SeasonMarker.all(history, season: new.season)
        }.value
        let details = await read
        guard !Task.isCancelled, year == self.year else { return }
        (markers, rescore, technique) = (found, details.0, details.1)
    }

    // MARK: What you did

    private func did(_ comparison: SeasonComparison) -> some View {
        // A year without any load has nothing to switch to.
        let metric = comparison.volume.load.points > 0 ? metric : .hours
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading("What You Did") {
                if comparison.volume.load.points > 0 {
                    SegmentedPicker("Show", selection: $metric, options: SeasonMetric.allCases) { $0.title(unit: comparison.loadUnit) }
                }
            }
            SeasonDoneCard(comparison: comparison, rescore: rescore, metric: metric)
            rows(comparison.volume.sports) { sport in
                Button { router.openWorkoutList(.sport(sport.family)) } label: { sportRow(sport, comparison, metric) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func sportRow(_ sport: SeasonVolume.Sport, _ comparison: SeasonComparison, _ metric: SeasonMetric) -> some View {
        /// Nil for a sport without any load.
        func total(_ sport: SeasonVolume.Sport) -> Double? {
            metric == .hours ? sport.minutes / 60 : sport.load.total > 0 ? sport.load.total : nil
        }
        // A sport's own load is points only for strength.
        let unit = sport.load.strengthPoints > 0 ? "points" : "TSS"
        let format = { (value: Double) in metric.label(value, unit: unit) }
        let isComparable = metric == .hours || comparison.hasComparableLoad
        let change = comparison.previous.flatMap { previous -> String? in
            guard isComparable, let now = total(sport) else { return nil }
            guard let before = previous.sports.first(where: { $0.family == sport.family }).flatMap(total) else {
                return "None \(comparison.previousName)"
            }
            return SeasonComparison.difference(now, before, format) ?? "As much"
        }
        let sessions = "\(sport.sessions) \(sport.sessions == 1 ? "session" : "sessions")"
        let distance = sport.distanceKm > 0 && SportFamily.triathlon.contains(sport.family)
            ? sport.family.distanceLabel(sport.distanceKm, decimals: 0) : nil
        // Strength without sets counts by heart rate or as entered, which the points don't tell.
        let parts = metric == .load && sport.load.strength > sport.load.strengthPoints ? sport.load.label() : nil
        return HStack(spacing: Theme.Spacing.m) {
            Image(systemName: sport.family.icon).foregroundStyle(sport.family.color).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(sport.family.displayName).font(.subheadline.weight(.medium))
                Text([change, sessions, parts].compactMap(\.self).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.s)
            VStack(alignment: .trailing, spacing: 2) {
                Text(total(sport).map(format) ?? "–").font(.subheadline.weight(.semibold))
                if let caption = metric == .hours ? distance : durationHM(sport.minutes) {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            Chevron()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(.rect)
    }

    // MARK: What you can do

    @ViewBuilder private func canDo(_ season: Season) -> some View {
        if let markers {
            let ordered = PerformanceMetric.all.compactMap { metric in markers.first { $0.key == metric.key } }
            if !ordered.isEmpty {
                section("What You Can Do") {
                    rows(ordered) { marker in
                        if let metric = PerformanceMetric.metric(for: marker.key) {
                            NavigationLink { MetricDetailDestination(metric: metric, range: .reaching(season.start)) } label: {
                                markerRow(marker, metric)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        } else {
            section("What You Can Do") {
                ProgressView().frame(maxWidth: .infinity).contentCard()
            }
        }
    }

    private func markerRow(_ marker: SeasonMarker, _ metric: PerformanceMetric) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            outcomeMark(marker.outcome).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(metric.title).font(.subheadline.weight(.medium))
                Text(caption(marker)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.s)
            VStack(alignment: .trailing, spacing: 2) {
                ChangeValues(from: marker.from, to: marker.value, metric: metric).font(.subheadline.weight(.semibold))
                if marker.outcome == .unsettled { Text("estimated").font(.caption).foregroundStyle(.secondary) }
            }
            Chevron()
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(.rect)
    }

    /// Up is always better, for a pace too.
    private func outcomeMark(_ outcome: SeasonMarker.Outcome) -> some View {
        let (icon, color): (String, Color) = switch outcome {
        case .improved: ("arrow.up.circle.fill", Theme.Palette.success)
        case .declined: ("arrow.down.circle.fill", Theme.Palette.warning)
        case .steady: ("equal.circle.fill", .secondary)
        case .unknown, .unsettled: ("circle.dotted", .secondary)
        }
        return Image(systemName: icon).font(.title3).foregroundStyle(color)
    }

    private func caption(_ marker: SeasonMarker) -> String {
        let since = marker.since.map { "since \($0.formatted(.dateTime.day().month(.abbreviated)))" } ?? ""
        return switch marker.outcome {
        case .improved: "Better \(since)"
        case .declined: "Lower \(since)"
        case .steady: "No clear change \(since)"
        case .unknown: "Nothing earlier in the season to compare with"
        case .unsettled: "Too few recent efforts to compare"
        }
    }

    // MARK: How you move

    @ViewBuilder private func howYouMove(_ technique: SeasonTechnique) -> some View {
        let found = (technique.runs?.rows ?? []) + (technique.swims?.rows ?? [])
        if !found.isEmpty {
            let about = [technique.runs.map(Self.about), technique.swims.map(Self.about)].compactMap(\.self)
            section("How You Move", info: about.joined(separator: "\n\n")) {
                rows(found) { techniqueRow($0) }
            }
        }
    }

    private func techniqueRow(_ row: SeasonTechnique.Row) -> some View {
        let isRise = row.change.isRise
        let color = row.figure.higherIsBetter.map { $0 == isRise ? Theme.Palette.success : Theme.Palette.warning } ?? .secondary
        return changeRow(title: row.figure.title, isRise: row.isReal ? isRise : nil, color: color, since: row.since) {
            ChangeValues(from: row.figure.format(row.change.before), to: row.figure.format(row.change.recent), unit: row.figure.unit)
        }
    }

    private static func about(_ runs: SeasonTechnique.Group<ClosedRange<Double>>) -> String {
        let pace = [runs.basis.upperBound, runs.basis.lowerBound].compactMap { MMSS.pace(speed: $0, over: 1000) }.joined(separator: " and ")
        guard !runs.rows.isEmpty else {
            return runs.sessions < 2 * SeasonTechnique.perSide
                ? "Running form needs \(2 * SeasonTechnique.perSide) runs at a similar pace to compare. This season: \(runs.sessions) between \(pace) /km."
                : "Running form is not compared: the season's runs between \(pace) /km lie too close together or changed in pace."
        }
        return "Averages of the season's first and last \(SeasonTechnique.perSide) runs between \(pace) /km, since these figures change with pace. Vertical ratio is the bounce as a share of the stride."
    }

    private static func about(_ swims: SeasonTechnique.Group<SeasonTechnique.Swimming>) -> String {
        let kind = "\(swims.basis.stroke) swims in a \(Int(swims.basis.poolMeters.rounded())) m pool"
        guard !swims.rows.isEmpty else {
            return swims.sessions < 2 * SeasonTechnique.perSide
                ? "SWOLF needs \(2 * SeasonTechnique.perSide) swims in the same stroke and pool length to compare. The most this season: \(swims.sessions) \(kind)."
                : "SWOLF is not compared: the season's \(kind) lie too close together."
        }
        return "SWOLF is the seconds plus the strokes of a length, here the average of the season's first and last \(SeasonTechnique.perSide) \(kind). Swimming faster lowers it too."
    }

    // MARK: What it cost

    private func cost(_ comparison: SeasonComparison) -> some View {
        section("What It Cost", info: signals.isEmpty ? nil : "Recovery and weight are averages of the first four weeks with readings and of \(comparison.season.isRunning ? "the" : "the year's") last four.") {
            if let week = comparison.volume.biggestWeek {
                StatStrip(stats: [
                    ("Average week", durationHM(comparison.volume.weeklyMinutes)),
                    ("Biggest week", durationHM(week.minutes)),
                    ("Week of", week.start.formatted(.dateTime.day().month(.abbreviated))),
                ])
            }
            if !signals.isEmpty {
                rows(signals) { signal in
                    if let metric = PerformanceMetric.metric(for: signal.key) {
                        NavigationLink { MetricDetailDestination(metric: metric, range: .reaching(comparison.season.start)) } label: {
                            signalRow(signal, metric)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func signalRow(_ signal: SeasonSignal, _ metric: PerformanceMetric) -> some View {
        let isRise = signal.change.isRise
        return changeRow(title: metric.title, isRise: signal.isReal ? isRise : nil, color: metric.color(isRise: isRise), since: signal.since) {
            ChangeValues(from: signal.change.before, to: signal.change.recent, metric: metric)
            Chevron()
        }
        .contentShape(.rect)
    }

    // MARK: Building blocks

    /// An average that rose, fell or (`isRise` nil) did neither clearly.
    private func changeRow<Values: View>(title: String, isRise: Bool?, color: Color, since: Date,
                                         @ViewBuilder values: () -> Values) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: isRise.map { $0 ? "arrow.up" : "arrow.down" } ?? "equal")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isRise == nil ? .secondary : color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text("\(isRise.map { $0 ? "Higher" : "Lower" } ?? "No clear change") since \(since.formatted(.dateTime.day().month(.abbreviated)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: Theme.Spacing.s)
            values().font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
    }

    private func section<Content: View>(_ title: String, info: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            SectionHeading(title) { if let info { InfoButton(info) } }
            content()
        }
    }

    private func rows<Item: Identifiable, Row: View>(_ items: [Item], @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 { Divider().padding(.leading, Theme.Spacing.l) }
                row(item)
            }
        }
        .contentCard(padding: 0)
    }
}
