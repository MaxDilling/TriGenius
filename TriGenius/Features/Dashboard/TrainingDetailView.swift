import SwiftUI

// MARK: - Training Detail View
//
// Per-activity detail. Summary metrics (duration, distance, TSS, avg HR,
// calories) come from the stored `WorkoutRecord` / its `detailsJSON`; the
// time-series charts render the stored `streamsData` streams, source-agnostic.

struct TrainingDetailView: View {
    let record: WorkoutRecord

    /// The legs of a multisport session, prepared for display. Decoded once in
    /// `init` — `record.segments` parses `segmentsJSON` on every access.
    private let legs: [Leg]

    /// One leg, with the name and color it carries through pill and chart
    /// bands. `name` is unique within the race so it can identify a row.
    private struct Leg: Identifiable {
        let index: Int
        let segment: WorkoutSegment
        let name: String
        let color: Color
        var id: Int { index }
    }

    init(record: WorkoutRecord) {
        self.record = record
        let segments = record.segments
        let totals = segments.reduce(into: [String: Int]()) { $0[$1.sport, default: 0] += 1 }
        var seen: [String: Int] = [:]
        self.legs = segments.enumerated().map { index, segment in
            seen[segment.sport, default: 0] += 1
            let ordinal = seen[segment.sport] ?? 1
            let title = Self.sportTitle(segment.sport)
            return Leg(
                index: index,
                segment: segment,
                name: segment.isTransition ? "T\(ordinal)"
                    : (totals[segment.sport] ?? 1) > 1 ? "\(title) \(ordinal)" : title,
                color: segment.isTransition ? .gray : segment.family.color)
        }
        self.hasRoute = ([record.streamsData] + legs.map(\.segment.streamsData))
            .contains { WorkoutStreams.contains(.latitude, in: $0) }
    }

    /// Known before the streams decode, so the route header holds its place
    /// from the first frame.
    private let hasRoute: Bool

    /// nil = the Total tab; otherwise the index into `legs`.
    @State private var selectedLeg: Int?
    /// Regular-width (iPad / Mac) two-pane layout. Measured, not size-class — a
    /// narrow iPad split view gets the phone column.
    @State private var isWide = false
    @State private var editingTSS = false
    @State private var editingSets: [StrengthSets.SetRow]?
    /// Every chart this page can show, built once per stored stream by `loadCharts`.
    @State private var charts = Charts()
    /// The performance markers this workout moved noticeably.
    @State private var markerMoves: [WorkoutMarkersCard.Row] = []
    @State private var detailsMemo = Memo<String, [String: Any]>()
    @State private var routeCursor = RouteCursor()

    private struct Charts {
        var whole: [WorkoutStreamModel] = []
        var legs: [[WorkoutStreamModel]] = []
        var race: [WorkoutStreamModel] = []
        /// The whole session's track — a multisport row's parent stream is
        /// empty, so there it is every leg's track in the leg's color.
        var route: [RouteTrack] = []
        /// The thresholds as of the workout's own date — what its TL was scored against.
        var scoredAgainst: PerformanceSnapshot?
    }

    /// What the charts are built from — a re-sync or rescore rewrites one of these.
    private struct ChartSource: Equatable {
        let streams: Data
        let details: String
        let segments: String
    }

    private var family: SportFamily { SportFamily(sportKey: record.sport) }
    private var structure: PlannedWorkoutStructure? { record.structure }
    private var details: [String: Any] {
        detailsMemo(record.detailsJSON) { record.details }
    }

    /// Multisport rows are marked (and tinted) by the link glyph, not by the
    /// `.other` family their parent sport key falls into.
    private var accent: Color { legs.isEmpty ? family.color : .accentColor }

    var body: some View {
        Group {
            if hasRoute && !isWide {
                RouteMapPage(tracks: routeTracks, focus: selectedLeg) { header } content: { compactBody.padding() }
            } else {
                ScrollView {
                    Group { if isWide { wideBody } else { compactBody } }.padding()
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1000 } action: { isWide = $0 }
        .environment(\.routeCursor, routeCursor)
        .task(id: ChartSource(streams: record.streamsData, details: record.detailsJSON,
                              segments: record.segmentsJSON)) {
            await loadCharts()
            markerMoves = await WorkoutMarkersCard.rows(for: record)
        }
        .background(Color.appBackground)
        .navigationTitle(legs.isEmpty ? Self.sportTitle(record.sport) : WorkoutSegments.sessionName(legs.map(\.segment)))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .modifier(WorkoutActions(record: record, showsMapStyle: hasRoute && !isWide, editingTSS: $editingTSS))
        .sheet(isPresented: Binding(get: { editingSets != nil }, set: { if !$0 { editingSets = nil } })) {
            StrengthSetsEditorSheet(activityId: record.id, rows: editingSets ?? [],
                                    plan: WorkoutPayloadBuilder.parseSteps(record.stepsJSON) ?? [])
        }
    }

    // MARK: Layouts
    //
    // One card set, two arrangements: the phone column, and — from ~1000pt of
    // width — two panes, a fixed summary rail beside the charts tiled across the
    // rest, so a wide window doesn't push every chart below the fold.

    private var compactBody: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if !hasRoute { header }
            HeroMetricsRow(metrics: heroMetrics)
            PlannedComparisonCard(record: record)
            plannedStructureCard
            if legs.isEmpty {
                strengthCard(details)
                ActivityMetricsCard(details: details)
                WorkoutZonesCard(details: details, charted: charts.whole, chartsLoaded: charts.scoredAgainst != nil)
                feelCard
                PreviousRunsCard(workout: record)
                markersCard
                streamsSection(charts.whole)
                SwimSection(details: details)
            } else {
                multisportSection
            }
        }
    }

    private var wideBody: some View {
        HStack(alignment: .top, spacing: Theme.Spacing.l) {
            VStack(spacing: Theme.Spacing.m) { rail }
                .frame(width: 372)
            VStack(spacing: Theme.Spacing.m) { chartPane }
                .frame(maxWidth: .infinity)
        }
    }

    /// The left rail: the header card with the hero figures of what is selected,
    /// (multisport) the segment pill and every number, top to bottom. The last
    /// card stretches so both panes end flush.
    @ViewBuilder
    private var rail: some View {
        let title = VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            header
            HeroMetricsRow(metrics: selectedLegValue.map {
                totalsMetrics($0.segment.durationMinutes, $0.segment.tss, $0.segment.distanceKm,
                              family: $0.segment.family, basis: $0.segment.tssBasis, isLeg: true)
            } ?? heroMetrics)
        }
        if hasRoute {
            RouteHeader(tracks: routeTracks, focus: selectedLeg) { title }
        } else {
            title.cardSurface()
        }
        if !legs.isEmpty { segmentPill }
        if let leg = selectedLegValue {
            ActivityMetricsCard(details: leg.segment.details, title: "\(leg.name) · Metrics")
            WorkoutZonesCard(details: leg.segment.details, charted: legCharts(leg), chartsLoaded: charts.scoredAgainst != nil)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            PlannedComparisonCard(record: record)
            plannedStructureCard
            ActivityMetricsCard(details: details, title: legs.isEmpty ? "Activity" : "Metrics", extra: transitionsRow)
            feelCard
            if legs.isEmpty { PreviousRunsCard(workout: record) }
            markersCard
            WorkoutZonesCard(details: details, charted: legs.isEmpty ? charts.whole : [], chartsLoaded: charts.scoredAgainst != nil)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// The right pane: the workout's defining metric full width, the rest tiled
    /// two-up. A card drops with its stream and the grid reflows.
    @ViewBuilder
    private var chartPane: some View {
        if let leg = selectedLegValue {
            let models = legCharts(leg)
            chartGrid(models, siblings: models, columns: models.count > 2 ? 2 : 1, height: 168)
                .environment(\.routeCursorBase, leg.segment.offsetSeconds)
            SwimSection(details: leg.segment.details)
        } else if legs.isEmpty {
            strengthCard(details)
            let models = charts.whole
            if let primary = models.first {
                WorkoutStreamCard(title: primary.title, model: primary, siblings: models, height: 180)
            }
            chartGrid(Array(models.dropFirst()), siblings: models, columns: 2, height: 150)
            SwimSection(details: details)
        } else {
            let models = charts.race
            chartGrid(models, siblings: models, columns: 1, height: 168,
                      bands: raceBands, suffix: " · full race")
        }
    }

    private func chartGrid(_ models: [WorkoutStreamModel], siblings: [WorkoutStreamModel],
                           columns: Int, height: CGFloat,
                           bands: [WorkoutStreamChart.Band] = [], suffix: String = "") -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.m), count: columns),
            spacing: Theme.Spacing.m
        ) {
            ForEach(models) { model in
                WorkoutStreamCard(title: model.title + suffix, model: model,
                                  siblings: siblings, bands: bands, height: height)
            }
        }
    }

    // MARK: Header

    /// Nil until the streams have decoded; the route header holds its place meanwhile.
    private var routeTracks: [RouteTrack]? { charts.route.isEmpty ? nil : charts.route }

    /// "27. September 2026, 07:34–16:32 · Garmin"
    private var dateLine: String {
        var line = record.date.formatted(date: .long, time: .omitted)
        if let time = Coerce.string(details["time"]), !time.isEmpty {
            line += ", " + time
            if let end = Coerce.string(details["end_time"]), !end.isEmpty { line += "–" + end }
        }
        let source = DataSource(storedSource: record.source)?.displayName
            ?? (record.source == "app" ? "TriGenius" : record.source)
        return line + " · " + source
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(record.name).font(.title2.bold())
            Text(dateLine)
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Hero metrics

    /// The totals of a workout or of one multisport leg.
    private func totalsMetrics(_ durationMinutes: Double, _ tss: Double?, _ distanceKm: Double,
                               family: SportFamily, basis: String?, isLeg: Bool = false) -> [HeroMetric] {
        let entered = basis == TSSCalculator.Basis.entered.label
        var metrics: [HeroMetric] = [
            HeroMetric(value: durationHM(durationMinutes), label: "Duration"),
            HeroMetric(value: tss.map { "\(Int($0.rounded()))" } ?? "—", label: entered ? "TSS entered by you" : "TSS",
                       note: entered ? (isLeg ? "This leg's part of the TSS you entered for the whole session."
                                              : "You entered this TSS. It counts everywhere in place of the calculated one.")
                           : basis.map { "TSS computed from \($0)" }
                               ?? (tss == nil && !isLeg ? "There is no data to calculate a TSS from." : nil),
                       edit: isLeg ? nil : { editingTSS = true }),
        ]
        if distanceKm > 0 {
            metrics.append(HeroMetric(value: family.distanceLabel(distanceKm, decimals: 1), label: "Distance"))
        }
        return metrics
    }

    private var heroMetrics: [HeroMetric] {
        let sets = record.recordedSets
        guard sets.isEmpty else {
            let hard = StrengthPoints.hardSets(sets).count
            return [
                HeroMetric(value: durationHM(record.durationMinutes), label: "Duration"),
                HeroMetric(value: "\(hard)", label: hard == 1 ? "Hard set" : "Hard sets"),
                HeroMetric(value: "\(Int(record.trainingLoad.strengthPoints.rounded()))", label: "Points", note: """
                    \(Int(StrengthPoints.perHardSet)) points per hard set; warm-ups and stretches don't count. \
                    They add to the strength part of your Fitness, in place of a TSS from heart rate.
                    """),
            ]
        }
        if family == .strength, !record.hasEnteredTSS, let tss = record.tss {
            return [
                HeroMetric(value: durationHM(record.durationMinutes), label: "Duration"),
                HeroMetric(value: "\(Int(tss.rounded()))", label: "TSS from heart rate", note: """
                    This session has no recorded sets, so it earns no points. Its TSS from heart rate \
                    adds to the strength part of your Fitness instead.
                    """, edit: { editingTSS = true }),
            ]
        }
        return totalsMetrics(record.durationMinutes, record.tss, record.distanceKm, family: family,
                             basis: record.hasEnteredTSS || !legs.isEmpty ? record.tssBasis : tssBasis)
    }

    @ViewBuilder
    private var plannedStructureCard: some View {
        if record.isPlanned, let structure, !structure.steps.isEmpty {
            PlannedStructureCard(structure: structure, accent: family.color,
                                 title: "Planned structure")
        }
    }

    // MARK: TSS provenance
    //
    // Surface where the TSS came from (via the hero TSS popover). Completed
    // activities derive TSS from their stored stream data via `TSSCalculator` —
    // we re-run the same dispatch (read-only) to label the source.

    private var tssBasis: String? {
        guard record.tss != nil, let snapshot = charts.scoredAgainst else { return nil }
        return TSSCalculator.compute(details: details, snapshot: snapshot,
                                     heartRate: record.storedHeartRateSamples).basis?.label
    }

    // MARK: Feel & RPE — the athlete's subjective read on the session

    @ViewBuilder
    private var feelCard: some View {
        if record.isCompleted {
            WorkoutFeedbackCard(record: record)
        }
    }

    // MARK: Performance markers this workout moved

    @ViewBuilder
    private var markersCard: some View {
        if !markerMoves.isEmpty {
            WorkoutMarkersCard(rows: markerMoves, date: record.date)
        }
    }

    // MARK: Segments — the legs of a multisport session
    //
    // A glass segment pill replaces one endless scroll through every leg: title
    // and pill stay put, only the blocks below swap. Each leg renders through the
    // same cards as a standalone workout — its details dict has the identical
    // schema and it carries its own streams, TSS and basis. "Total" keeps the
    // whole-race view.

    /// The leg the pill has selected; nil on the Total tab.
    private var selectedLegValue: Leg? {
        selectedLeg.flatMap { $0 < legs.count ? legs[$0] : nil }
    }

    @ViewBuilder
    private var multisportSection: some View {
        segmentPill
        if let leg = selectedLegValue {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                Text(leg.name).font(.title3.weight(.bold))
                Text(legSummary(leg.segment))
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            ActivityMetricsCard(details: leg.segment.details, title: "Metrics")
            WorkoutZonesCard(details: leg.segment.details, charted: legCharts(leg), chartsLoaded: charts.scoredAgainst != nil)
            streamsSection(legCharts(leg))
                .environment(\.routeCursorBase, leg.segment.offsetSeconds)
            SwimSection(details: leg.segment.details)
        } else {
            ActivityMetricsCard(details: details, title: "Metrics", extra: transitionsRow)
            WorkoutZonesCard(details: details, chartsLoaded: charts.scoredAgainst != nil)
            feelCard
            raceCharts
        }
    }

    private var segmentPill: some View {
        HStack(spacing: 0) {
            pillSegment(nil)
            ForEach(legs) { pillSegment($0) }
        }
        .padding(Theme.Spacing.xs)
        .glassEffect(.regular, in: .capsule)
    }

    private func pillSegment(_ leg: Leg?) -> some View {
        let active = selectedLeg == leg?.index
        let color = leg?.color ?? accent
        return Button {
            selectedLeg = leg?.index
        } label: {
            VStack(spacing: 2) {
                Image(systemName: leg.map(Self.legIcon) ?? "link")
                    .font(.footnote)
                    .foregroundStyle(active ? color : .secondary)
                Text(MMSS.elapsed((leg?.segment.durationMinutes ?? record.durationMinutes) * 60))
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(active ? .primary : .secondary)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.s)
            .background(active ? color.opacity(0.22) : .clear, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: active)
    }

    /// Time spent in transition — a race total the leg cards can't show.
    private var transitionsRow: [DetailRow] {
        let minutes = legs.filter(\.segment.isTransition).reduce(0) { $0 + $1.segment.durationMinutes }
        guard minutes > 0 else { return [] }
        return [.init(label: "Transitions", value: MMSS.elapsed(minutes * 60) + " total", icon: "clock")]
    }

    /// The legs shaded behind a race-long trace.
    private var raceBands: [WorkoutStreamChart.Band] {
        legs.map {
            WorkoutStreamChart.Band(
                start: $0.segment.offsetSeconds,
                end: $0.segment.offsetSeconds + $0.segment.durationMinutes * 60,
                color: $0.color)
        }
    }

    /// The race-long traces, with the legs shaded behind them.
    @ViewBuilder
    private var raceCharts: some View {
        let models = charts.race
        ForEach(models) { model in
            WorkoutStreamCard(title: "\(model.title) · full race", model: model,
                              siblings: models, bands: raceBands)
        }
    }

    private static func legIcon(_ leg: Leg) -> String {
        leg.segment.isTransition ? "chevron.right.2" : leg.segment.family.icon
    }

    /// The sport's family name, except for the sports the families collapse into
    /// `.other`, which would otherwise all read "Other". Those show their own
    /// sport key ("hiking" → "Hiking").
    private static func sportTitle(_ sport: String) -> String {
        let family = SportFamily(sportKey: sport)
        guard family == .other else { return family.displayName }
        return sport.replacingOccurrences(of: "_", with: " ").capitalized
    }

    /// "1:12:04 · 40.2 km · 118 TSS" — the parts this leg actually measured.
    private func legSummary(_ segment: WorkoutSegment) -> String {
        var parts = [MMSS.elapsed(segment.durationMinutes * 60)]
        if segment.distanceKm > 0 { parts.append(segment.family.distanceLabel(segment.distanceKm)) }
        if let tss = segment.tss { parts.append("\(Int(tss.rounded())) TSS") }
        return parts.joined(separator: " · ")
    }

    private func streamsSection(_ models: [WorkoutStreamModel]) -> some View {
        ForEach(models) { model in
            WorkoutStreamCard(title: model.title, model: model, siblings: models)
        }
    }

    private func legCharts(_ leg: Leg) -> [WorkoutStreamModel] {
        leg.index < charts.legs.count ? charts.legs[leg.index] : []
    }

    /// Decoding a long ride's 1 Hz streams costs tens of ms — too much for a
    /// `body` pass — so it runs once per source, off the main actor.
    private func loadCharts() async {
        let decoded = await Self.decode([(record.streamsData, family)] + legs.map { ($0.segment.streamsData, $0.segment.family) })
        let snapshot = await Self.resolve(
            TrainingDataStore.shared.performanceHistory(), asOf: record.date,
            keys: PerformanceHistory.scoringKeys(sport: record.sport, multisport: !legs.isEmpty))
        guard !Task.isCancelled else { return }
        let wPrime = Self.wPrime(snapshot)
        let legStreams = Array(zip(legs, decoded.dropFirst()))
        let route = [RouteTrack(id: -1, streams: decoded[0].streams, startingAt: 0, color: family.color)]
            + legStreams.map {
                RouteTrack(id: $0.index, streams: $1.streams, startingAt: $0.segment.offsetSeconds, color: $0.color)
            }
        charts = Charts(
            whole: WorkoutStreamModel.models(from: decoded[0].streams, details: details, family: family,
                                             wPrime: wPrime, kilometres: decoded[0].kilometres),
            legs: legStreams.map {
                WorkoutStreamModel.models(from: $1.streams, details: $0.segment.details, family: $0.segment.family,
                                          wPrime: wPrime, kilometres: $1.kilometres)
            },
            race: WorkoutStreamModel.raceModels(legs: legStreams.map { ($0.segment.offsetSeconds, $1.streams) }),
            route: route.compactMap { $0 },
            scoredAgainst: snapshot)
    }

    /// The thresholds as of the workout's own date, as ingest scored it — for a ride, a
    /// critical-power posterior, too slow for a `body` pass.
    @concurrent private static func resolve(_ history: PerformanceHistory, asOf date: Date,
                                            keys: Set<String>?) async -> PerformanceSnapshot {
        history.snapshot(asOf: date, resolving: keys)
    }

    /// The (CP, W′) a ride's W′ balance is read against — those of its own day, the rule
    /// TL follows — and where they came from, so a balance on an estimate never reads
    /// as a measurement.
    private static func wPrime(_ s: PerformanceSnapshot) -> (cp: Double, kJ: Double, basis: String)? {
        guard let cp = s.criticalPower, let kJ = s.wPrimeKJ else { return nil }
        let source = s.criticalPowerIsEstimated || s.wPrimeIsEstimated ? "estimated" : "entered"
        return (cp, kJ, String(format: "CP %d W, W′ %.1f kJ, %@", Int(cp.rounded()), kJ, source))
    }

    /// The streams of each source, and a run's kilometres.
    @concurrent private static func decode(_ sources: [(blob: Data, family: SportFamily)]) async
        -> [(streams: WorkoutAnalysis.Streams, kilometres: [WorkoutAnalysis.Stretch])] {
        sources.map { source in
            let streams = WorkoutStreams.decode(source.blob) ?? [:]
            return (streams, source.family == .run
                ? WorkoutAnalysis(streams, family: .run).splits(everyMeters: 1000) : [])
        }
    }

    // MARK: Strength
    //
    // What the watch actually counted, set by set (`strength.exercises`, written
    // at ingest). Garmin's classifier names the exercise itself, so a set the
    // athlete improvised still shows up — this is the record, beside the plan it
    // was linked to. Once the athlete has saved their own corrections, the
    // review is done and no set is flagged any more; a session logged live in
    // the app (`app:`) is the athlete's own count and never needs one.

    @ViewBuilder
    private func strengthCard(_ details: [String: Any]) -> some View {
        let rows = StrengthSets.rows(performed: (details["strength"] as? [String: Any])?["exercises"] as? [[String: Any]] ?? [])
        if !rows.isEmpty {
            let corrected = record.completedActivityId.hasPrefix("app:") || record.overridesJSON.jsonObject?["strength"] != nil
            let plan = WorkoutPayloadBuilder.parseSteps(record.stepsJSON) ?? []
            let lines = StrengthSets.comparison(planned: plan, performed: rows)
                .map { corrected ? StrengthSets.Line(set: $0.set, plan: $0.plan) : $0 }
            ExerciseSetsCard(blocks: [StrengthSets.Block(items: [.exercise(lines)])],
                             captions: StrengthSets.plannedCaptions(plan, performed: rows)) { editingSets = rows }
        }
    }
}
