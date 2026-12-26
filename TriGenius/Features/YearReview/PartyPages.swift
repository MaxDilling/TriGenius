#if os(iOS)
import SwiftUI

// MARK: - Party pages
//
// The year of two athletes side by side, the host on the left on both devices. Every page
// says who did more of what and none who is better; a value one of them lacks reads "not
// recorded".

struct PartyStory: View {
    let session: PartySession
    let comparison: PartyComparison
    let onClose: () -> Void

    var body: some View {
        StoryPlayer(pages: comparison.pages, index: Binding { session.page } set: { session.turn(to: $0) },
                    turnsPages: session.side == .left, isHeldElsewhere: session.isHeldByOther, onHold: session.hold, onClose: onClose) { page in
            switch page {
            case .opening: PartyOpening(comparison: comparison, side: session.side)
            case .hours: PartyColumns(comparison: comparison)
            case .days: PartyDays(comparison: comparison)
            case .distances:
                PartyRows(comparison: comparison, title: "How far you went", rows: comparison.distances.map(Self.row),
                          verdict: comparison.whoWentFurther, color: SportFamily.swim.color)
            case .longest:
                PartyRows(comparison: comparison, title: "Furthest in one go", rows: comparison.longest.map(Self.row),
                          verdict: "The longest single session in each sport.", color: SportFamily.bike.color)
            case .runs:
                PartyRows(comparison: comparison, title: "Fastest on foot", rows: comparison.runs.map { meters, pair in
                    .init(id: PaceCurve.distanceLabel(meters), icon: nil, color: SportFamily.run.color, pair: pair, format: { MMSS.elapsed(Double($0)) },
                          length: { 1 / Double($0) })
                }, verdict: "The best recorded times of \(String(comparison.left.year)).", color: SportFamily.run.color)
            case .finale: PartyFinale(comparison: comparison) { session.turn(to: 0) }
            }
        }
    }

    private static func row(_ family: SportFamily, _ pair: PartyComparison.Pair) -> PartyRows.Row {
        .init(id: family.displayName, icon: family.icon, color: family.color, pair: pair, format: \.partyKm)
    }
}

private extension PartyComparison {
    static let colors = (left: Color(red: 0.18, green: 0.82, blue: 0.72), right: Color(red: 1, green: 0.55, blue: 0.36))

    func name(_ side: Side) -> String { side == .left ? left.name : right.name }

    /// "Anna trained 12:30h more.", or what keeps it from being said.
    func verdict(_ pair: Pair, _ sentence: (String, String) -> String, _ format: (Int) -> String) -> String {
        guard isFair else { return Self.unfair(self) }
        guard let ahead = pair.ahead else { return "Exactly level." }
        return sentence(name(ahead), format(pair.difference))
    }

    static func unfair(_ comparison: PartyComparison) -> String {
        let late = [comparison.left, comparison.right].filter { !$0.isComplete }.map(\.name)
        let records = late.count == 2 ? "Both your records start" : "\(late.first ?? "")'s records start"
        return "\(records) later in the year, so this is side by side and not a comparison."
    }

    /// "Anna went further in the water and on the bike, Ben on foot."
    var whoWentFurther: String {
        guard isFair else { return Self.unfair(self) }
        func places(_ side: Side) -> String? {
            let places = distances.filter { $0.pair.ahead == side }.map { $0.family == .swim ? "in the water" : $0.family == .bike ? "on the bike" : "on foot" }
            return places.isEmpty ? nil : places.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        }
        switch (places(.left), places(.right)) {
        case (let a?, let b?): return "\(left.name) went further \(a), \(right.name) \(b)."
        case (let a?, nil): return "\(left.name) went further \(a)."
        case (nil, let b?): return "\(right.name) went further \(b)."
        case (nil, nil): return "Exactly level."
        }
    }
}

/// Both names over their halves of a page.
private struct PartyNames: View {
    let comparison: PartyComparison

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.l) {
            Text(comparison.left.name).foregroundStyle(PartyComparison.colors.left).frame(maxWidth: .infinity, alignment: .leading)
            Text(comparison.right.name).foregroundStyle(PartyComparison.colors.right).frame(maxWidth: .infinity, alignment: .trailing).multilineTextAlignment(.trailing)
        }
        .font(.title2.bold())
        .lineLimit(2)
        .minimumScaleFactor(0.7)
    }
}

/// Turns true once the page is up; at once with Reduce Motion.
private struct Entrance<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn = false

    var body: some View {
        content(isIn).onAppear {
            if reduceMotion { isIn = true } else { withAnimation(.spring(duration: 1.1, bounce: 0.2).delay(0.25)) { isIn = true } }
        }
    }
}

// MARK: Opening

private struct PartyOpening: View {
    let comparison: PartyComparison
    let side: PartyComparison.Side

    var body: some View {
        Entrance { isIn in
            StoryPage(alignment: .leading) {
                GeometryReader { proxy in
                    ZStack {
                        Half(isTop: true).fill(LinearGradient(colors: [PartyComparison.colors.left.mix(with: StoryGround.night, by: 0.3), PartyComparison.colors.left.mix(with: StoryGround.night, by: 0.75)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .offset(x: isIn ? 0 : -proxy.size.width - Half.overlap)
                        Half(isTop: false).fill(LinearGradient(colors: [PartyComparison.colors.right.mix(with: StoryGround.night, by: 0.7), PartyComparison.colors.right.mix(with: StoryGround.night, by: 0.25)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .offset(x: isIn ? 0 : proxy.size.width + Half.overlap)
                    }
                }
                .background(StoryGround.night)
            } message: {
                VStack(spacing: 0) {
                    name(comparison.left.name, isYou: side == .left).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    Text("Two athletes, one \(String(comparison.left.year))").font(.title2.bold())
                    name(comparison.right.name, isYou: side == .right).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                }
                .padding(.top, 60)
                .opacity(isIn ? 1 : 0)
            }
        }
    }

    private func name(_ name: String, isYou: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.system(size: 58, weight: .black, design: .rounded)).lineLimit(1).minimumScaleFactor(0.4)
            Text("That's you").font(.title3.weight(.medium)).opacity(isYou ? 1 : 0)
        }
    }

    private nonisolated struct Half: Shape {
        /// Reaches past the sides, which the spring's overshoot would otherwise bare.
        static let overlap: CGFloat = 40
        let isTop: Bool

        func path(in rect: CGRect) -> Path {
            Path { path in
                let y = isTop ? rect.minY : rect.maxY
                let left = rect.minX - Self.overlap, right = rect.maxX + Self.overlap
                func edge(_ x: CGFloat) -> CGFloat { rect.height * (0.58 - 0.16 * x / max(rect.width, 1)) }
                path.addLines([CGPoint(x: left, y: y), CGPoint(x: right, y: y),
                               CGPoint(x: right, y: edge(right)), CGPoint(x: left, y: edge(left))])
                path.closeSubpath()
            }
        }
    }
}

// MARK: Hours

/// Two columns from zero, as tall as the hours.
private struct PartyColumns: View {
    let comparison: PartyComparison

    var body: some View {
        let pair = comparison.minutes, most = Double(max(pair.left ?? 0, pair.right ?? 0, 1))
        StoryPage {
            StoryGround(color: Theme.Palette.fitness, from: .top, to: .bottom)
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                Text("Time you both put in").font(.title.bold())
                Entrance { isIn in
                    HStack(alignment: .bottom, spacing: Theme.Spacing.l) {
                        column(pair.left ?? 0, most, PartyComparison.colors.left, isIn)
                        column(pair.right ?? 0, most, PartyComparison.colors.right, isIn)
                    }
                }
                .frame(maxHeight: .infinity)
                PartyNames(comparison: comparison)
                Text(comparison.verdict(pair, { "\($0) trained \($1) more." }, { durationHM(Double($0)) }))
                    .font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 60)
        }
    }

    private func column(_ minutes: Int, _ most: Double, _ color: Color, _ isIn: Bool) -> some View {
        GeometryReader { proxy in
            VStack(spacing: Theme.Spacing.s) {
                Spacer(minLength: 0)
                Text(durationHM(Double(minutes))).font(.system(.title, design: .rounded, weight: .heavy)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                RoundedRectangle(cornerRadius: Theme.Radius.l, style: .continuous).fill(color.gradient)
                    .frame(height: max((proxy.size.height - 50) * Double(minutes) / most * (isIn ? 1 : 0), 2))
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: Days

/// A ring each, the whole ring being every day of the period.
private struct PartyDays: View {
    let comparison: PartyComparison

    var body: some View {
        let pair = comparison.trainedDays
        StoryPage {
            StoryGround(color: Theme.Palette.recovery, from: .bottomTrailing, to: .topLeading)
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                Text("Days you trained").font(.title.bold())
                Entrance { isIn in
                    VStack(spacing: Theme.Spacing.l) {
                        ring(comparison.left, PartyComparison.colors.left, isIn).frame(maxWidth: .infinity, alignment: .leading)
                        ring(comparison.right, PartyComparison.colors.right, isIn).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(maxHeight: .infinity)
                Text("Out of \(comparison.left.days). " + comparison.verdict(pair, { "\($0) trained on \($1) more." }, { "\($0)" }))
                    .font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 60)
        }
    }

    private func ring(_ summary: PartySummary, _ color: Color, _ isIn: Bool) -> some View {
        ZStack {
            Circle().inset(by: 10).stroke(.white.opacity(0.15), lineWidth: 20)
            Circle().inset(by: 10).trim(from: 0, to: isIn ? Double(summary.trainedDays) / Double(summary.days) : 0)
                .stroke(color, style: StrokeStyle(lineWidth: 20, lineCap: .round)).rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(summary.trainedDays)").font(.system(size: 50, weight: .heavy, design: .rounded)).monospacedDigit()
                Text(summary.name).font(.headline).foregroundStyle(color).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
            }
            .padding(30)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 220, maxHeight: 220)
    }
}

// MARK: Rows

/// One row per sport or distance, both values from the middle outwards.
private struct PartyRows: View {
    struct Row: Identifiable {
        let id: String
        let icon: String?
        let color: Color
        let pair: PartyComparison.Pair
        let format: (Int) -> String
        /// What the bar is as long as: the value, or for a time the speed behind it.
        var length: (Int) -> Double = { Double($0) }
    }

    let comparison: PartyComparison
    let title: String
    let rows: [Row]
    let verdict: String
    let color: Color

    var body: some View {
        StoryPage {
            StoryGround.night.overlay {
                RadialGradient(colors: [color.mix(with: StoryGround.night, by: 0.35), .clear], center: .top, startRadius: 0, endRadius: 640)
            }
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                Text(title).font(.title.bold())
                PartyNames(comparison: comparison)
                Entrance { isIn in
                    VStack(spacing: Theme.Spacing.xl * 1.5) { ForEach(rows) { row($0, isIn) } }
                }
                .frame(maxHeight: .infinity)
                Text(verdict).font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 60)
        }
    }

    private func row(_ row: Row, _ isIn: Bool) -> some View {
        let left = row.pair.left.map(row.length), right = row.pair.right.map(row.length)
        let most = max(left ?? 0, right ?? 0)
        return VStack(spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                if let icon = row.icon { Image(systemName: icon).foregroundStyle(row.color) }
                Text(row.id)
            }
            .font(.title3.bold())
            HStack(spacing: Theme.Spacing.xs) {
                bar(left, most, PartyComparison.colors.left, .trailing, isIn)
                bar(right, most, PartyComparison.colors.right, .leading, isIn)
            }
            HStack {
                value(row, row.pair.left, .left)
                Spacer()
                value(row, row.pair.right, .right)
            }
        }
    }

    private func bar(_ value: Double?, _ most: Double, _ color: Color, _ edge: Alignment, _ isIn: Bool) -> some View {
        GeometryReader { proxy in
            Capsule().fill(.white.opacity(0.1))
            if let value {
                Capsule().fill(color)
                    .frame(width: max(proxy.size.width * value / max(most, .leastNonzeroMagnitude) * (isIn ? 1 : 0), 20))
                    .frame(maxWidth: .infinity, alignment: edge)
            }
        }
        .frame(height: 20)
    }

    @ViewBuilder private func value(_ row: Row, _ value: Int?, _ side: PartyComparison.Side) -> some View {
        if let value {
            HStack(spacing: Theme.Spacing.xs) {
                Text(row.format(value)).font(.system(.title, design: .rounded, weight: .heavy)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                if row.pair.ahead == side { Image(systemName: "checkmark.circle.fill").font(.subheadline).accessibilityLabel("ahead") }
            }
        } else {
            Text("not recorded").font(.subheadline).opacity(0.8)
        }
    }
}

// MARK: Finale

private struct PartyFinale: View {
    let comparison: PartyComparison
    let onReplay: () -> Void

    var body: some View {
        StoryPage(alignment: .center) {
            FinaleSky()
        } message: {
            VStack(spacing: Theme.Spacing.xl) {
                Spacer(minLength: 60)
                if AppSettings.storedGamification() {
                    HStack(spacing: -10) {
                        StreakMascot(mood: .proud, width: 130).scaleEffect(x: -1)
                        StreakMascot(mood: .proud, width: 130)
                    }
                }
                if comparison.togetherMeters > 0 {
                    StoryMessage(kicker: "Together you covered", value: Double(comparison.togetherMeters) / 1000, format: \.yearKm, unit: "km",
                                 caption: rest, alignment: .center)
                } else {
                    StoryMessage(kicker: "Together you trained", value: Double(comparison.togetherMinutes), format: durationHM,
                                 caption: workouts, alignment: .center)
                }
                Spacer(minLength: 0)
                Button(action: onReplay) { Text("Watch Again").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .fontWeight(.semibold)
                    .frame(maxWidth: 420)
            }
        }
    }

    private var workouts: String { "In \(comparison.togetherWorkouts.formatted()) workouts, \(comparison.left.name) and \(comparison.right.name)." }
    private var rest: String {
        "In \(durationHM(Double(comparison.togetherMinutes))) and \(comparison.togetherWorkouts.formatted()) workouts.\nWell done, \(comparison.left.name) and \(comparison.right.name)."
    }
}
#endif
