import SwiftUI
import Charts

// MARK: - Fitness & Form detail
//
// The PMC on one time axis, like the ATP chart: Fitness and Fatigue as lines on the
// load scale, Form on its own scale on the right, centred so zero sits mid-plot,
// filled from zero and drawn beneath the load lines. With strength training the area
// under Fitness stacks its two parts, endurance below and strength on top. The weekly ramp rate follows as
// its own chart. Dashed tails are the projection from planned workouts. Scrubbing the
// PMC moves the header readout.

struct PMCDetailView: View {
    let result: PMCResult
    @State var range: TimeRange
    @State private var plan: ATPPlan?

    private var showsStrength: Bool { result.snapshot?.showsStrength == true }

    private static let aboutStrength = """
        Fitness adds up two parts. Endurance comes from TL. Strength comes from points, 3 for every hard set — a set that is neither a warm-up nor a stretch — so an hour of around 18 sets earns about 54. Points are a convention, not a measurement, and not TL: they replace a strength session's heart-rate TL, never add to it. A strength session without recorded sets has no points, so its heart-rate TL counts in the strength part instead.

        A part holds when a week's training is seven times its value. What the season plan says about a race looks at endurance alone, because strength work doesn't make you a faster marathoner by itself.
        """

    private static let aboutPlanWithoutStrength = """
        Your season plan doesn't include strength yet, so it is compared with your endurance part, and the ramp rate too. You can include it on the season plan's page.
        """

    private var aboutParts: String {
        guard showsStrength else { return "" }
        return Self.aboutStrength + "\n\n" + (result.hidesStrength(from: plan) ? Self.aboutPlanWithoutStrength + "\n\n" : "")
    }

    var body: some View {
        let weeks = range.weeks(first: result.points.first?.date)
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                PMCPanel(result: result, range: range)
                if showsStrength { StrengthSourceNote(result: result) }
                if showsStrength, let hold = WeeklyHold(result) { WeeklyHoldCard(hold: hold) }
                SectionHeading(result.hidesStrength(from: plan) ? "Endurance ramp rate" : "Ramp rate")
                RampRateChart(model: RampRateModel(
                    weeks: RampRate.weeklySeries(points: result.counted(by: plan).points, weeks: weeks),
                    planned: RampRate.weeklySeries(points: plan?.planCurve ?? [], weeks: weeks),
                    maxRampRate: plan?.maxRampRate))
                SectionHeading("About Fitness & Form")
                Text("""
                    Every workout gets a training load (TL) score from its duration and intensity — an hour at your threshold scores 100.

                    Fitness (CTL, chronic training load) is your average daily load over roughly the last six weeks, with recent days counting more: it rises slowly as your body adapts to training.

                    Fatigue (ATL, acute training load) is the same over roughly the last week: it jumps after hard days and falls quickly with rest.

                    Form (TSB, training stress balance) is fitness minus fatigue. Negative form is normal while you build — you are tired, but getting fitter; positive form means you are fresh, which is what you want on race day. Dashed lines are projected from your planned workouts.

                    \(aboutParts)The ramp rate is how much your fitness changes per week. With a season plan, the shaded band runs up to your plan's maximum ramp rate, and weeks above it turn red: building faster raises the risk of injury and overtraining.
                    """)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .contentCard()
            }
            .padding(Theme.Spacing.l)
        }
        .background(Color.appBackground)
        .navigationTitle("Fitness & Form")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .rangeMenu($range)
        .task { plan = ATPEngine.current() }
    }
}

/// The readout and the PMC chart. Owns the scrub, so a scrub step re-renders only
/// this panel, against series and scales cut once per range.
private struct PMCPanel: View {
    let points: [PMCPoint]
    /// Forecast prefixed with the last historic point, so the dashed continuation
    /// joins the solid curve at "today".
    let forecastLine: [PMCPoint]
    let allPoints: [PMCPoint]
    /// Top of the load scale, rounded up to the next 10 above the highest CTL / ATL.
    let loadMax: Double
    /// Largest |TSB| the Form scale spans each way from its middle zero, floored so a
    /// near-flat curve isn't blown up.
    let formMax: Double
    /// Whether the plot stacks the two parts under Fitness.
    let stacked: Bool

    @State private var scrubDate: Date?

    init(result: PMCResult, range: TimeRange) {
        points = result.points.filter { range.contains($0.date) }
        forecastLine = result.forecast.isEmpty ? [] : points.last.map { [$0] + result.forecast } ?? []
        allPoints = points + result.forecast
        stacked = result.snapshot?.showsStrength == true
        let loadPeak = allPoints.map { max($0.ctl, $0.atl) }.max() ?? 0
        loadMax = max((loadPeak * 1.1 / 10).rounded(.up) * 10, 10)
        let formPeak = allPoints.map { abs($0.tsb) }.max() ?? 0
        formMax = max((formPeak * 1.1 / 10).rounded(.up) * 10, 20)
    }

    private func formY(_ tsb: Double) -> Double { loadMax / 2 * (1 + tsb / formMax) }
    private func tsb(atY y: Double) -> Double { (y / (loadMax / 2) - 1) * formMax }

    private func isForecast(_ p: PMCPoint) -> Bool { p.date > (points.last?.date ?? .distantFuture) }

    private func nearestPoint(to date: Date) -> PMCPoint? {
        allPoints.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    var body: some View {
        if let p = scrubDate.flatMap(nearestPoint) ?? points.last { readout(p) }
        chart
    }

    /// Health-style header: the three values at the scrubbed day, else today.
    private func readout(_ p: PMCPoint) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.m) {
                value("Fitness", Theme.Palette.fitness, p, \.ctl)
                Divider()
                value("Fatigue", Theme.Palette.fatigue, p, \.atl)
                Divider()
                value("Form", Theme.Palette.form, p, \.tsb)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Spacing.m) {
                Text(p.date.formatted(.dateTime.day().month(.abbreviated).year()) + (isForecast(p) ? " · projected" : ""))
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if stacked {
                    legend("Endurance", Theme.Palette.fitness)
                    legend("Strength", Theme.Palette.strength)
                }
            }
        }
    }

    /// A total, and under it the endurance and strength parts it adds up from.
    private func value(_ label: String, _ color: Color, _ p: PMCPoint, _ metric: (PMCValues) -> Double) -> some View {
        let shown = p.shown(metric)
        return VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(color)
            Text("\(shown.total)").font(.largeTitle.bold()).monospacedDigit()
            if stacked {
                part(shown.endurance, Theme.Palette.fitness)
                part(shown.strength, Theme.Palette.strength)
            }
        }
    }

    private func part(_ value: Int, _ color: Color) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text("\(value)").font(.subheadline.weight(.semibold)).monospacedDigit()
        }
    }

    private func legend(_ label: String, _ color: Color) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Chart

    /// Declared back to front — Charts draws later series on top.
    private var chart: some View {
        let form = Theme.Palette.form.opacity(0.6)
        return Chart {
            if stacked {
                ForEach(allPoints) { p in
                    AreaMark(x: .value("Date", p.date), yStart: .value("Zero", 0), yEnd: .value("Endurance", p.endurance.ctl),
                             series: .value("Series", "Endurance"))
                        .foregroundStyle(Theme.Palette.fitness.opacity(0.18))
                }
                ForEach(allPoints) { p in
                    AreaMark(x: .value("Date", p.date), yStart: .value("Endurance", p.endurance.ctl), yEnd: .value("Fitness", p.ctl),
                             series: .value("Series", "Strength"))
                        .foregroundStyle(Theme.Palette.strength.opacity(0.45))
                }
            }
            RuleMark(y: .value("Form zero", formY(0)))
                .foregroundStyle(form.opacity(0.4))
                .lineStyle(StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
            ForEach(allPoints) { p in
                AreaMark(x: .value("Date", p.date),
                         yStart: .value("Form zero", formY(0)), yEnd: .value("Form", formY(p.tsb)))
                    .foregroundStyle(Theme.Palette.form.opacity(0.08))
            }
            series("Form", form) { formY($0.tsb) }
            series("Fatigue", Theme.Palette.fatigue) { $0.atl }
            series("Fitness", Theme.Palette.fitness) { $0.ctl }
            if let date = scrubDate {
                RuleMark(x: .value("Scrub", date))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXScale(domain: (allPoints.first?.date ?? Date())...(allPoints.last?.date ?? Date()))
        .chartYScale(domain: 0...loadMax)
        .chartYAxis {
            AxisMarks(position: .leading)
            AxisMarks(position: .trailing, values: [-1, -0.5, 0, 0.5, 1].map { formY($0 * formMax) }) { value in
                AxisTick()
                AxisValueLabel {
                    if let y = value.as(Double.self) {
                        Text("\(Int(tsb(atY: y).rounded()))").foregroundStyle(Theme.Palette.form)
                    }
                }
            }
        }
        .chartScrubbing($scrubDate) { nearestPoint(to: $0)?.date }
        .frame(height: 260)
    }

    /// One PMC series: solid through today, dashed and faded over the projection.
    @ChartContentBuilder
    private func series(_ name: String, _ color: Color, _ y: @escaping (PMCPoint) -> Double) -> some ChartContent {
        ForEach(points) { line($0.date, y($0), name, color) }
        ForEach(forecastLine) { line($0.date, y($0), name + " (proj)", color.opacity(0.45), dash: [4, 3]) }
    }

    private func line(_ date: Date, _ value: Double, _ series: String,
                      _ color: Color, dash: [CGFloat] = []) -> some ChartContent {
        LineMark(x: .value("Date", date), y: .value(series, value),
                 series: .value("Series", series))
            .foregroundStyle(color)
            .lineStyle(StrokeStyle(lineWidth: 2, dash: dash))
    }
}
