import SwiftUI

// MARK: - Year in review: the pages
//
// Each has one message, one number and a look of its own. What a page draws carries the
// number it stands beside, or nothing but colour: no drawing suggests a figure that isn't one.

/// The three sports' colours crossing the page.
struct StoryBands: View, Animatable {
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let colors = SportFamily.triathlon.map(\.color)
            let breadth = size.width * 0.34
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.rotate(by: .degrees(-32))
            let reach = hypot(size.width, size.height)
            for (i, color) in colors.enumerated() {
                let part = min(max(progress * 1.6 - Double(i) * 0.3, 0), 1)
                let x = (Double(i) - 1) * breadth
                let band = CGRect(x: x - breadth / 2, y: reach / 2 - reach * part, width: breadth, height: reach * part)
                context.fill(Path(band), with: .linearGradient(
                    Gradient(colors: [color.mix(with: StoryGround.night, by: 0.2), color.mix(with: StoryGround.night, by: 0.6)]),
                    startPoint: CGPoint(x: 0, y: -reach / 2), endPoint: CGPoint(x: 0, y: reach / 2)))
            }
        }
    }
}

struct OpeningPage: View {
    let year: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var size = 210
    @State private var isIn = false

    var body: some View {
        let digits = String(year).map(String.init), isRunning = Calendar.current.component(.year, from: .now) == year
        StoryPage {
            StoryGround.night.overlay { StoryBands(progress: isIn ? 1 : 0) }
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                VStack(alignment: .leading, spacing: -size * 0.28) {
                    line(Array(digits.prefix(2)), from: 0)
                    line(Array(digits.dropFirst(2)), from: 2)
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text(isRunning ? "Your year so far" : "Your year").font(.largeTitle.bold())
                    Text(isRunning ? "January 1 to today, in your own numbers." : "January to December, in your own numbers.")
                        .font(.title3.weight(.medium))
                }
                .opacity(isIn ? 1 : 0)
                .animation(.easeOut(duration: 0.6).delay(reduceMotion ? 0 : 0.9), value: isIn)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Your \(String(year))\(isRunning ? " so far" : "")")
        }
        .onAppear {
            if reduceMotion { isIn = true } else { withAnimation(.easeOut(duration: 1.3)) { isIn = true } }
        }
    }

    private func line(_ digits: [String], from: Int) -> some View {
        HStack(spacing: -8) {
            ForEach(digits.indices, id: \.self) { i in
                Text(digits[i])
                    .font(.system(size: size, weight: .black, design: .rounded))
                    .offset(y: isIn || reduceMotion ? 0 : 160)
                    .opacity(isIn ? 1 : 0)
                    .animation(reduceMotion ? nil : .spring(duration: 0.8, bounce: 0.3).delay(0.25 + 0.12 * Double(from + i)), value: isIn)
            }
        }
    }
}

// MARK: Hours

/// Every day of the year as a dot, as large as its training.
struct HoursPage: View {
    let review: YearReview

    var body: some View {
        StoryPage {
            StoryGround(color: Theme.Palette.fitness, from: .top, to: .bottom)
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                dots.frame(maxHeight: 520)
                StoryMessage(kicker: "You trained", value: review.volume.minutes, format: durationHM, caption: caption)
            }
            .padding(.top, 60)
        }
    }

    private var caption: String {
        let count = review.volume.workouts, days = review.volume.trainedDays
        let facts = "\(count.formatted()) \(count == 1 ? "workout" : "workouts") on \(days) of \(review.days.count) days."
        guard let previous = review.comparison.previous else { return facts }
        let more = SeasonComparison.difference(review.volume.minutes, previous.minutes, durationHM)
        return facts + " " + (more.map { "\($0) than" } ?? "As much as") + " \(review.comparison.previousName)."
    }

    private var dots: some View {
        let start = review.season.start, end = Calendar.current.date(byAdding: .year, value: 1, to: start) ?? start
        let count = Calendar.current.dateComponents([.day], from: start, to: end).day ?? 365
        let days = review.days, most = max(days.max() ?? 1, 1)
        let light = Theme.Palette.fitness.mix(with: .white, by: 0.75)
        return StoryCanvas(duration: 3) { context, size, time in
            // As many columns as make the dots largest.
            let columns = Int((Double(count) * size.width / max(size.height, 1)).squareRoot().rounded(.up))
            let rows = (count + columns - 1) / columns
            let cell = min(size.width / Double(columns), size.height / Double(rows))
            let top = size.height - cell * Double(rows)
            var rest = Path(), ahead = Path(), trained = Path(), fresh = Path()
            let reached = StoryCurve.easeOut(time, from: 0.3, over: 2.5) * Double(days.count)
            for day in 0..<count {
                let center = CGPoint(x: (Double(day % columns) + 0.5) * cell, y: top + (Double(day / columns) + 0.5) * cell)
                func dot(_ share: Double) -> Path {
                    let d = cell * share
                    return Path(ellipseIn: CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d))
                }
                if day >= days.count { ahead.addPath(dot(0.12)) }
                else if days[day] <= 0 || Double(day) > reached { rest.addPath(dot(0.2)) }
                else {
                    let share = 0.4 + 0.52 * (days[day] / most).squareRoot()
                    if reached - Double(day) < 12, reached < Double(days.count) - 0.5 { fresh.addPath(dot(min(share * 1.25, 1.1))) }
                    else { trained.addPath(dot(share)) }
                }
            }
            context.fill(ahead, with: .color(.white.opacity(0.2)))
            context.fill(rest, with: .color(.white.opacity(0.4)))
            context.fill(trained, with: .color(light))
            context.fill(fresh, with: .color(.white))
        }
    }
}

// MARK: Distance

/// A band per sport with its own distance; equal bands, so no size suggests a share.
struct DistancePage: View {
    let sports: [SeasonVolume.Sport]
    let total: Double
    /// The days of the season so far.
    let days: Int
    let isRunning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn = false

    var body: some View {
        StoryPage {
            StoryGround.night
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                Spacer(minLength: 70)
                VStack(spacing: Theme.Spacing.s) {
                    ForEach(Array(sports.enumerated()), id: \.element.id) { index, sport in
                        band(sport, index)
                    }
                }
                .padding(.horizontal, -Theme.Spacing.xl)
                StoryMessage(kicker: Self.deed(sports.map(\.family)), value: total, format: \.yearKm, unit: "km",
                             caption: "That is \((total / Double(max(days, 1))).formatted(.number.precision(.fractionLength(1)))) km for every day of the year\(isRunning ? " so far" : "").")
            }
        }
        .onAppear { isIn = true }
    }

    static func deed(_ families: [SportFamily]) -> String {
        let verbs = families.map { $0 == .swim ? "swam" : $0 == .bike ? "rode" : "ran" }
        return "You " + verbs.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
    }

    private func band(_ sport: SeasonVolume.Sport, _ index: Int) -> some View {
        let offset: CGFloat = isIn || reduceMotion ? 0 : (index.isMultiple(of: 2) ? -900 : 900)
        return HStack(spacing: Theme.Spacing.l) {
            Image(systemName: sport.family.icon).font(.system(.largeTitle, weight: .semibold)).frame(width: 56)
            Spacer(minLength: 0)
            (Text(sport.distanceKm.yearKm).font(.system(.largeTitle, design: .rounded, weight: .heavy))
             + Text(" km").font(.title3.bold()))
                .monospacedDigit()
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .frame(maxHeight: 130)
        .frame(minHeight: 84)
        .background(LinearGradient(colors: [sport.family.color.mix(with: StoryGround.night, by: 0.15), sport.family.color.mix(with: StoryGround.night, by: 0.5)],
                                   startPoint: .leading, endPoint: .trailing))
        .offset(x: offset)
        .animation(.spring(duration: 0.9, bounce: 0.15).delay(0.15 + 0.18 * Double(index)), value: isIn)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(sport.family.displayName), \(sport.distanceKm.yearKm) kilometres")
    }
}

// MARK: Longest workout

/// A ring per hour, the last one as far as it got.
struct LongestPage: View {
    let longest: YearReview.Longest

    var body: some View {
        StoryPage {
            StoryGround(color: longest.family.color, from: .bottomLeading, to: .topTrailing)
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                HourRings(minutes: longest.minutes, color: longest.family.color.mix(with: .white, by: 0.7))
                    .frame(maxWidth: 380, maxHeight: 380)
                    .frame(maxWidth: .infinity)
                    .overlay { Image(systemName: longest.family.icon).font(.system(size: 34, weight: .bold)) }
                StoryMessage(kicker: "Your longest workout", value: longest.minutes, format: durationHM, caption: caption)
            }
            .padding(.top, 60)
        }
    }

    private var caption: String {
        let day = longest.day.formatted(.dateTime.day().month(.wide))
        let distance = longest.distanceKm >= 1 ? ", \(longest.family.distanceLabel(longest.distanceKm, decimals: 0))" : ""
        return "\(longest.name)\n\(day)\(distance)"
    }
}

struct HourRings: View {
    let minutes: Double
    let color: Color

    var body: some View {
        let hours = max(minutes / 60, 0.01), rings = Int(hours.rounded(.up))
        StoryCanvas(duration: 2.4) { [color] context, size, time in
            let radius = min(size.width, size.height) / 2, inner = 38.0
            let pitch = min((radius - inner) / Double(rings), 30), width = pitch * 0.62
            let done = StoryCurve.easeOut(time, from: 0.3, over: 2) * hours
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            for ring in 0..<rings {
                let r = inner + (Double(ring) + 0.5) * pitch
                let style = StrokeStyle(lineWidth: width, lineCap: .round)
                func arc(_ share: Double) -> Path {
                    Path { $0.addArc(center: center, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * share), clockwise: false) }
                }
                context.stroke(arc(1), with: .color(.white.opacity(0.13)), style: style)
                let share = min(max(done - Double(ring), 0), 1)
                if share > 0 { context.stroke(arc(share), with: .color(color), style: style) }
            }
        }
    }
}

// MARK: Routes

struct RoutesPage: View {
    let routes: [RouteLine]

    var body: some View {
        StoryPage {
            RouteHeatMap(lines: routes)
                .overlay {
                    LinearGradient(stops: [.init(color: StoryGround.night.opacity(0.75), location: 0), .init(color: .clear, location: 0.22),
                                           .init(color: .clear, location: 0.45), .init(color: StoryGround.night.opacity(0.97), location: 0.82)],
                                   startPoint: .top, endPoint: .bottom)
                }
        } message: {
            StoryMessage(kicker: "You left", value: Double(routes.count), format: { Int($0.rounded()).formatted() }, unit: "tracks",
                         caption: "The map shows the ones around home. The stronger a line, the more often you came back.")
        }
    }
}

// MARK: Best effort

struct EffortPage: View {
    let effort: YearReview.Effort
    let year: Int

    var body: some View {
        StoryPage {
            StoryGround(color: color, from: .leading, to: .trailing).overlay { SpeedLines() }
        } message: {
            switch effort {
            case .run(let points):
                message("Your fastest \(PaceCurve.distanceLabel(points[0].meters))", points[0].seconds, MMSS.elapsed, "",
                        "\(MMSS.format(points[0].secondsPerKm)) /km, on \(day(points[0].date)).",
                        points.dropFirst().map { (PaceCurve.distanceLabel($0.meters), MMSS.elapsed($0.seconds)) })
            case .bike(let points):
                message("Your best \(Self.span(points[0].durationSeconds))", points[0].watts, watts, "W",
                        "Average power, on \(day(points[0].date)).",
                        points.dropFirst().map { (Self.span($0.durationSeconds), "\(watts($0.watts)) W") })
            }
        }
    }

    private var color: Color { if case .run = effort { SportFamily.run.color } else { SportFamily.bike.color } }
    private var watts: (Double) -> String { { Int($0.rounded()).formatted() } }
    private func day(_ date: Date) -> String { date.formatted(.dateTime.day().month(.wide)) }
    private static func span(_ seconds: Int) -> String { seconds == 3600 ? "hour" : "\(seconds / 60) minutes" }

    private func message(_ kicker: String, _ value: Double, _ format: @escaping (Double) -> String, _ unit: String,
                         _ caption: String, _ others: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            StoryMessage(kicker: kicker, value: value, format: format, unit: unit, caption: caption)
            if !others.isEmpty {
                HStack(spacing: Theme.Spacing.xl) {
                    ForEach(others, id: \.0) { label, value in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(value).font(.title2.bold()).monospacedDigit()
                            Text(label.prefix(1).uppercased() + label.dropFirst()).font(.subheadline.weight(.medium))
                        }
                    }
                }
            }
        }
    }
}

/// Streaks passing by, for as long as the page is up.
private struct SpeedLines: View {
    var body: some View {
        StoryCanvas(duration: nil) { context, size, time in
            for i in 0..<38 {
                // Two unrelated ratios, so place and speed never line up.
                let seed = (Double(i) * 0.618_034).truncatingRemainder(dividingBy: 1)
                let speed = 0.35 + 0.65 * (Double(i) * 0.754_878).truncatingRemainder(dividingBy: 1)
                let length = size.width * (0.25 + 0.5 * speed)
                let travel = size.width + length * 2
                let x = ((time + 3) * speed * 520 + seed * travel).truncatingRemainder(dividingBy: travel) - length
                let y = size.height * (0.08 + 0.46 * (Double(i) + 0.5) / 38)
                let line = Path { $0.move(to: CGPoint(x: x - length, y: y)); $0.addLine(to: CGPoint(x: x, y: y)) }
                context.stroke(line, with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(0.15 + 0.5 * speed)]),
                                                           startPoint: CGPoint(x: x - length, y: y), endPoint: CGPoint(x: x, y: y)),
                               style: StrokeStyle(lineWidth: 1.5 + 4 * speed, lineCap: .round))
            }
        }
    }
}

// MARK: Marker

/// The value climbing from where it stood.
struct MarkerPage: View {
    let marker: MarkerMilestone
    let metric: PerformanceMetric
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var climbed = 0.0

    var body: some View {
        let light = metric.accent.mix(with: .white, by: 0.6)
        StoryPage {
            StoryGround.night.overlay {
                RadialGradient(colors: [metric.accent.mix(with: StoryGround.night, by: 0.1), .clear],
                               center: UnitPoint(x: 0.95, y: 0.12), startRadius: 0, endRadius: 620)
            }
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                ZStack {
                    Climb().stroke(.white.opacity(0.15), style: StrokeStyle(lineWidth: 16, lineCap: .round, lineJoin: .round))
                    Climb().trim(from: 0, to: climbed)
                        .stroke(LinearGradient(colors: [light.opacity(0.5), .white], startPoint: .bottomLeading, endPoint: .topTrailing),
                                style: StrokeStyle(lineWidth: 16, lineCap: .round, lineJoin: .round))
                }
                .padding(.horizontal, Theme.Spacing.l)
                .overlay(alignment: .bottomLeading) {
                    Text(metric.format(marker.from)).font(.title2.bold()).monospacedDigit().offset(y: 48)
                }
                .frame(maxHeight: 280)
                .padding(.bottom, 56)
                StoryMessage(kicker: marker.headline(metric), value: marker.to, format: metric.format, unit: metric.unit,
                             caption: "\(metric.paceDistanceM == nil ? "Up" : "Down") from \(metric.format(marker.from)) \(metric.unit) on \(marker.since.formatted(.dateTime.day().month(.wide))).")
            }
            .padding(.top, 80)
        }
        .onAppear {
            if reduceMotion { climbed = 1 } else { withAnimation(.easeInOut(duration: 1.7).delay(0.3)) { climbed = 1 } }
        }
    }

    private nonisolated struct Climb: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                              control1: CGPoint(x: rect.midX, y: rect.maxY), control2: CGPoint(x: rect.midX, y: rect.minY))
            }
        }
    }
}

// MARK: Streak

/// The weeks on plan as acorn-gold beads around the squirrel; only with gamification.
struct StreakPage: View {
    let weeks: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        StoryPage {
            StoryGround(color: Theme.Palette.streak, from: .bottom, to: .top)
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                beads.overlay { StreakMascot(mood: .proud, width: 190) }
                    .frame(maxWidth: 360, maxHeight: 360)
                    .frame(maxWidth: .infinity)
                StoryMessage(kicker: "On plan", value: Double(weeks), format: { Int($0.rounded()).formatted() }, unit: "weeks",
                             caption: "In a row, your longest run of the year. A squirrel knows what that takes: one at a time.")
            }
            .padding(.top, 60)
        }
    }

    private var beads: some View {
        StoryCanvas(duration: 2.4) { [weeks] context, size, time in
            let radius = min(size.width, size.height) / 2 - 14
            // Side by side over the squirrel's head, closing to a full circle over the weeks.
            let step = min(2 * .pi / Double(weeks), 0.42), bead = min(radius * step * 0.66, 38)
            for i in 0..<weeks {
                let width = bead * StoryCurve.easeOut(time, from: 0.3 + 1.5 * Double(i) / Double(weeks), over: 0.4)
                let angle = -Double.pi / 2 + step * (Double(i) - Double(weeks - 1) / 2)
                let center = CGPoint(x: size.width / 2 + cos(angle) * radius, y: size.height / 2 + sin(angle) * radius)
                context.fill(Path(ellipseIn: CGRect(x: center.x - width / 2, y: center.y - width / 2, width: width, height: width)),
                             with: .color(Theme.Palette.form.mix(with: .white, by: 0.35)))
            }
        }
    }
}

// MARK: Finale

struct FinalePage: View {
    let review: YearReview
    let onReplay: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn = false

    var body: some View {
        StoryPage(alignment: .center) {
            FinaleSky()
        } message: {
            VStack(spacing: Theme.Spacing.xl) {
                Spacer(minLength: 60)
                if AppSettings.storedGamification() { StreakMascot(mood: .proud, width: 150) }
                VStack(spacing: Theme.Spacing.s) {
                    Text(title).font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    Text(line).font(.title3.weight(.medium))
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                Grid(horizontalSpacing: Theme.Spacing.s, verticalSpacing: Theme.Spacing.s) {
                    GridRow {
                        tile(durationHM(review.volume.minutes), "trained")
                        tile(review.volume.workouts.formatted(), review.volume.workouts == 1 ? "workout" : "workouts")
                    }
                    GridRow {
                        tile(review.volume.trainedDays.formatted(), review.volume.trainedDays == 1 ? "day" : "days")
                        if review.distanceKm > 0 { tile("\(review.distanceKm.yearKm) km", "covered") }
                        else if let week = review.volume.biggestWeek { tile(durationHM(week.minutes), "biggest week") }
                    }
                }
                Spacer(minLength: 0)
                Button(action: onReplay) { Text("Watch Again").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .fontWeight(.semibold)
                    .frame(maxWidth: 420)
            }
            .opacity(isIn ? 1 : 0)
            .offset(y: isIn || reduceMotion ? 0 : 24)
        }
        .onAppear { withAnimation(.easeOut(duration: 0.8).delay(reduceMotion ? 0 : 0.2)) { isIn = true } }
    }

    private var title: String { review.isRunning ? "And \(String(review.season.year)) isn't over" : "That was \(String(review.season.year))" }

    private var line: String {
        guard review.isRunning else { return "Every one of these hours was yours." }
        let end = Calendar.current.date(byAdding: .year, value: 1, to: review.season.start) ?? review.season.end
        let left = Calendar.current.dateComponents([.day], from: review.season.end, to: end).day ?? 0
        return left == 0 ? "This is its last day." : "\(left) \(left == 1 ? "day" : "days") still to come. Here is what you have so far."
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.subheadline.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.l)
        .background(.white.opacity(0.14), in: .rect(cornerRadius: Theme.Radius.l, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Night, lit from below, with the fireworks of a milestone.
struct FinaleSky: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zero: Date?

    var body: some View {
        LinearGradient(colors: [StoryGround.night, Theme.Palette.sport(.bike).mix(with: StoryGround.night, by: 0.55),
                                Theme.Palette.sport(.run).mix(with: StoryGround.night, by: 0.35)], startPoint: .top, endPoint: .bottom)
            .overlay {
                GeometryReader { proxy in
                    if let zero {
                        let frame = proxy.frame(in: .global)
                        FireworksView(show: .milestone, color: SportFamily.run.color, zero: zero,
                                      ring: CGRect(x: frame.midX - 60, y: frame.minY + frame.height * 0.3, width: 120, height: 120))
                    }
                }
            }
            .task {
                guard !reduceMotion else { return }
                zero = .now + 0.5
                try? await Task.sleep(for: .seconds(0.5 + FireworkShow.milestone.end))
                zero = nil
            }
    }
}
