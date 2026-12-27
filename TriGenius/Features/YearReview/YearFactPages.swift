import SwiftUI

// MARK: - Year in review: the pages over `YearFacts`

/// Every page here: its drawing over its number, both on a ground of its own.
private struct FactPage<Art: View>: View {
    let color: Color
    let text: StoryText
    var from: UnitPoint = .topLeading, to: UnitPoint = .bottomTrailing
    @ViewBuilder let art: Art

    var body: some View {
        StoryPage {
            StoryGround(color: color, from: from, to: to)
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                art.frame(maxWidth: .infinity, maxHeight: 380)
                StoryMessage(text: text)
            }
            .padding(.top, 60)
        }
    }
}

// MARK: Clock

/// A dial of 24 hours, midnight on top: a ray per hour, as long as workouts began in it.
struct ClockPage: View {
    let clock: YearClock
    let text: StoryText

    var body: some View {
        FactPage(color: Theme.Palette.recovery, text: text, from: .bottom, to: .top) {
            let most = Double(clock.hours.max() ?? 1)
            StoryCanvas(duration: 2.4) { [clock] context, size, time in
                let center = CGPoint(x: size.width / 2, y: size.height / 2), radius = min(size.width, size.height) / 2 - 20, inner = radius * 0.3
                func point(_ hour: Double, _ r: Double) -> CGPoint {
                    let angle = hour / 24 * 2 * .pi - .pi / 2
                    return CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
                }
                for hour in 0..<24 {
                    // In the middle of its hour, so 18:00 to 19:00 lies between their marks.
                    let middle = Double(hour) + 0.5, isMost = hour == clock.hour
                    let grown = StoryCurve.easeOut(time, from: 0.3 + 0.05 * Double((hour + 24 - YearClock.dayStart) % 24), over: 0.7)
                    let length = (radius - inner) * Double(clock.hours[hour]) / most * grown
                    let style = StrokeStyle(lineWidth: inner * 0.2, lineCap: .round)
                    context.stroke(Path { $0.move(to: point(middle, inner)); $0.addLine(to: point(middle, radius)) }, with: .color(.white.opacity(0.07)), style: style)
                    guard clock.hours[hour] > 0 else { continue }
                    context.stroke(Path { $0.move(to: point(middle, inner)); $0.addLine(to: point(middle, inner + max(length, 0.1))) },
                                   with: .color(isMost ? Color.yellow : .white.opacity(0.75)), style: style)
                }
                for hour in [0, 6, 12, 18] {
                    context.draw(Text("\(hour)").font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(.white.opacity(0.8)), at: point(Double(hour), radius + 13))
                }
            }
        }
    }
}

// MARK: Climb

/// The metres climbed day after day as the flank of a mountain, with the heights it passed.
struct ClimbPage: View {
    let climb: YearClimb
    /// The days the whole calendar year has.
    let days: Int
    let text: StoryText

    var body: some View {
        let marks = Self.marks(climb.meters)
        FactPage(color: .teal, text: text, from: .top, to: .bottom) {
            StoryCanvas(duration: 2.8) { [climb, days] context, size, time in
                let top = max(climb.meters, marks.last?.size ?? 0) * 1.06
                func y(_ meters: Double) -> Double { size.height * (1 - meters / top) }
                func x(_ day: Int) -> Double { size.width * Double(day) / Double(days) }
                let shown = StoryCurve.easeOut(time, from: 0.2, over: 2.4) * size.width
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: size.height))
                for (day, meters) in climb.days.enumerated() { ridge.addLine(to: CGPoint(x: x(day + 1), y: y(meters))) }
                var flank = ridge
                flank.addLine(to: CGPoint(x: x(climb.days.count), y: size.height))
                flank.closeSubpath()
                var climbed = context
                climbed.clip(to: Path(CGRect(x: -10, y: -20, width: shown + 10, height: size.height + 20)))
                climbed.fill(flank, with: .linearGradient(Gradient(colors: [.white.opacity(0.85), .white.opacity(0.12)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                climbed.stroke(ridge, with: .color(.white), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                for mark in marks {
                    let line = Path { $0.move(to: CGPoint(x: 0, y: y(mark.size))); $0.addLine(to: CGPoint(x: size.width, y: y(mark.size))) }
                    context.stroke(line, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 6]))
                    context.draw(Text(mark.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white), at: CGPoint(x: 0, y: y(mark.size) - 3), anchor: .bottomLeading)
                }
            }
        }
    }

    /// Everest once and as often as it was climbed, up to five lines; below it the mountain the page names.
    private static func marks(_ meters: Double) -> [(name: String, size: Double)] {
        let everest = YearLandmark.everest.size, times = Int(meters / everest)
        guard times > 0 else {
            return YearLandmark.matching(meters, in: YearLandmark.heights).map { [("\($0.size.formatted()) m", $0.size)] } ?? []
        }
        let step = (times + 4) / 5
        return stride(from: step, through: times, by: step).map { ($0 == 1 ? "Everest" : "\($0) × Everest", Double($0) * everest) }
    }
}

// MARK: Record

/// The old furthest and the new one as two roads at the same scale.
struct RecordPage: View {
    let record: YearRecord
    let text: StoryText

    var body: some View {
        let family = record.family
        FactPage(color: family.color, text: text, from: .topTrailing, to: .bottomLeading) {
            let before = family.distanceLabel(record.before, decimals: 1), now = family.distanceLabel(record.km, decimals: 1)
            StoryCanvas(duration: 2.6) { [record] context, size, time in
                let scale = size.width / record.km, height = min(size.height * 0.2, 64)
                func road(_ km: Double, _ middle: Double, _ reached: Double, _ color: Color, _ label: String) {
                    let width = max(km * scale * reached, height)
                    let lane = Path(roundedRect: CGRect(x: 0, y: middle - height / 2, width: width, height: height), cornerRadius: height / 2)
                    context.fill(lane, with: .color(color))
                    var inside = context
                    inside.clip(to: lane)
                    let line = Path { $0.move(to: CGPoint(x: height / 2, y: middle)); $0.addLine(to: CGPoint(x: size.width, y: middle)) }
                    inside.stroke(line, with: .color(.black.opacity(0.28)), style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [14, 14]))
                    context.draw(Text(label).font(.system(size: 20, weight: .heavy, design: .rounded)).foregroundStyle(.white),
                                 at: CGPoint(x: width - 2, y: middle - height / 2 - 6), anchor: .bottomTrailing)
                }
                road(record.before, size.height * 0.4, StoryCurve.easeOut(time, from: 0.2, over: 0.9), .white.opacity(0.4), before)
                road(record.km, size.height * 0.78, StoryCurve.easeOut(time, from: 1, over: 1.4), .white, now)
            }
        }
    }
}

// MARK: Newcomer

/// Every session as a stroke of the tally, crossed off in fives.
struct NewcomerPage: View {
    let newcomer: YearNewcomer
    let text: StoryText

    var body: some View {
        FactPage(color: newcomer.family.color, text: text, from: .bottomLeading, to: .topTrailing) {
            StoryCanvas(duration: 2.6) { [sessions = newcomer.sessions] context, size, time in
                let groups = (sessions + 4) / 5
                // As many columns as make the strokes largest.
                let columns = max(1, (1...max(groups, 1)).max { a, b in Self.cell(size, groups, a) < Self.cell(size, groups, b) } ?? 1)
                let cell = min(Self.cell(size, groups, columns), 110), rows = (groups + columns - 1) / columns
                let top = size.height - Double(rows) * cell
                for i in 0..<sessions {
                    let drawn = StoryCurve.easeOut(time, from: 0.3 + 1.9 * Double(i) / Double(sessions), over: 0.25)
                    guard drawn > 0 else { continue }
                    let group = i / 5, stroke = i % 5
                    let origin = CGPoint(x: Double(group % columns) * cell, y: top + Double(group / columns) * cell)
                    // Drawn by hand: no two lean alike.
                    let lean = (Double(i) * 0.618_034).truncatingRemainder(dividingBy: 1) - 0.5
                    let from, to: CGPoint
                    if stroke < 4 {
                        let x = origin.x + cell * (0.16 + 0.17 * Double(stroke))
                        (from, to) = (CGPoint(x: x + lean * cell * 0.07, y: origin.y + cell * 0.14), CGPoint(x: x - lean * cell * 0.05, y: origin.y + cell * (0.84 + lean * 0.05)))
                    } else {
                        (from, to) = (CGPoint(x: origin.x + cell * 0.02, y: origin.y + cell * (0.72 + lean * 0.08)), CGPoint(x: origin.x + cell * 0.8, y: origin.y + cell * (0.26 + lean * 0.08)))
                    }
                    let end = CGPoint(x: from.x + (to.x - from.x) * drawn, y: from.y + (to.y - from.y) * drawn)
                    context.stroke(Path { $0.move(to: from); $0.addLine(to: end) }, with: .color(.white), style: StrokeStyle(lineWidth: max(cell * 0.075, 2), lineCap: .round))
                }
            }
        }
    }

    private static nonisolated func cell(_ size: CGSize, _ groups: Int, _ columns: Int) -> Double {
        min(size.width / Double(columns), size.height / Double((groups + columns - 1) / columns))
    }
}

// MARK: Week

/// Monday to Sunday, the hours stacked by sport.
struct WeekPage: View {
    let week: YearWeek
    let text: StoryText

    var body: some View {
        let letters = Calendar.current.veryShortStandaloneWeekdaySymbols
        FactPage(color: Theme.Palette.info, text: text, from: .topTrailing, to: .bottomLeading) {
            StoryCanvas(duration: 2.2) { [week] context, size, time in
                let most = max(week.days.map { $0.reduce(0) { $0 + $1.minutes } }.max() ?? 1, 1)
                let column = size.width / 7, foot = size.height - 28
                for (i, parts) in week.days.enumerated() {
                    let grown = StoryCurve.easeOut(time, from: 0.2 + 0.14 * Double(i), over: 0.8)
                    let x = Double(i) * column + column * 0.12, width = column * 0.76
                    let total = parts.reduce(0) { $0 + $1.minutes }
                    let height = max((foot - 4) * total / most * grown, total > 0 ? 4 : 0)
                    var bars = context
                    bars.clip(to: Path(roundedRect: CGRect(x: x, y: foot - height, width: width, height: height), cornerRadius: min(9, height / 2)))
                    var y = foot
                    for part in parts {
                        let h = height * part.minutes / max(total, 1)
                        bars.fill(Path(CGRect(x: x, y: y - h, width: width, height: h)), with: .color(Theme.Palette.sport(part.family).mix(with: .white, by: 0.35)))
                        y -= h
                    }
                    if total == 0 { context.fill(Path(ellipseIn: CGRect(x: x + width / 2 - 3, y: foot - 6, width: 6, height: 6)), with: .color(.white.opacity(0.4))) }
                    context.draw(Text(letters[(i + 1) % 7]).font(.system(size: 16, weight: .bold, design: .rounded)).foregroundStyle(.white), at: CGPoint(x: x + width / 2, y: size.height - 10))
                }
            }
        }
    }
}

// MARK: Row

/// The days in a row as leaves torn off a calendar.
struct RowPage: View {
    /// The first day and how many follow on it, itself included.
    let start: Date
    let count: Int
    let text: StoryText

    var body: some View {
        let numbers = (0..<count).map { Calendar.current.component(.day, from: Calendar.current.date(byAdding: .day, value: $0, to: start) ?? start) }
        FactPage(color: Theme.Palette.success, text: text, from: .top, to: .bottom) {
            StoryCanvas(duration: 2.6) { context, size, time in
                let columns = min(max(Int((Double(count) * size.width / size.height).squareRoot().rounded(.up)), min(count, 4)), 14)
                let rows = (count + columns - 1) / columns
                let cell = min(size.width / Double(columns), size.height / Double(rows)), top = size.height - cell * Double(rows)
                for (i, number) in numbers.enumerated() {
                    let landed = StoryCurve.easeOut(time, from: 0.2 + 1.8 * Double(i) / Double(count), over: 0.4)
                    guard landed > 0 else { continue }
                    let lean = ((Double(i) * 0.618_034).truncatingRemainder(dividingBy: 1) - 0.5) * 9
                    var leaf = context
                    leaf.opacity = landed
                    leaf.translateBy(x: (Double(i % columns) + 0.5) * cell, y: top + (Double(i / columns) + 0.5) * cell - (1 - landed) * 40)
                    leaf.rotate(by: .degrees(lean * landed))
                    let side = cell * 0.84, box = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
                    let paper = Path(roundedRect: box, cornerRadius: side * 0.14)
                    leaf.fill(paper, with: .color(.white))
                    var head = leaf
                    head.clip(to: paper)
                    head.fill(Path(CGRect(x: box.minX, y: box.minY, width: side, height: side * 0.24)), with: .color(Theme.Palette.danger))
                    leaf.draw(Text("\(number)").font(.system(size: side * 0.46, weight: .heavy, design: .rounded)).foregroundStyle(StoryGround.night), at: CGPoint(x: 0, y: side * 0.13))
                }
            }
        }
    }
}

// MARK: Comeback

/// The year's days as grass on the horizon; where they set in again, the sun comes up.
struct ComebackPage: View {
    /// The minutes trained on each day so far.
    let days: [Double]
    /// The days the whole calendar year has.
    let length: Int
    let gap: Range<Int>
    let text: StoryText

    var body: some View {
        FactPage(color: Theme.Palette.sport(.run), text: text, from: .bottom, to: .top) {
            StoryCanvas(duration: 2.8) { [days, length, gap] context, size, time in
                let horizon = size.height * 0.72, step = size.width / Double(length), most = max(days.max() ?? 1, 1)
                let up = StoryCurve.easeOut(time, from: 0.6, over: 1.8), radius = min(size.width, size.height) * 0.27
                var sky = context
                sky.clip(to: Path(CGRect(x: 0, y: -80, width: size.width, height: horizon + 80)))
                let sun = CGPoint(x: min(max(Double(gap.upperBound) * step, radius * 0.8), size.width - radius * 0.8), y: horizon + radius * (1.1 - 1.5 * up))
                for (scale, opacity) in [(1.9, 0.08), (1.45, 0.14), (1, 1.0)] {
                    let r = radius * scale
                    sky.fill(Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: 2 * r, height: 2 * r)), with: .color(Color.yellow.mix(with: .white, by: 0.35).opacity(opacity)))
                }
                context.fill(Path(CGRect(x: 0, y: horizon, width: size.width, height: 2.5)), with: .color(.white))
                for (day, minutes) in days.enumerated() where minutes > 0 {
                    let grown = day < gap.lowerBound ? 1 : StoryCurve.easeOut(time, from: 0.9 + 1.4 * Double(day - gap.upperBound) / Double(length), over: 0.4)
                    let height = (size.height - horizon - 6) * (0.2 + 0.8 * (minutes / most).squareRoot()) * grown
                    context.fill(Path(CGRect(x: Double(day) * step, y: horizon + 6, width: max(step * 0.7, 0.8), height: height)), with: .color(.white.opacity(day < gap.lowerBound ? 0.5 : 0.95)))
                }
            }
            // To the screen's sides, where the sun's glow may end.
            .padding(.horizontal, -Theme.Spacing.xl)
        }
    }
}

// MARK: Heartbeats

/// Rings that go out at the athlete's own average rate.
struct HeartPage: View {
    let perMinute: Double
    let text: StoryText

    var body: some View {
        FactPage(color: Theme.Palette.danger, text: text, from: .top, to: .bottom) {
            StoryCanvas(duration: nil) { [perMinute] context, size, time in
                let center = CGPoint(x: size.width / 2, y: size.height / 2), radius = min(size.width, size.height) / 2
                let beat = time * perMinute / 60, phase = beat.truncatingRemainder(dividingBy: 1)
                for ring in 0..<4 {
                    let age = (Double(ring) + phase) / 4, r = radius * (0.34 + 0.66 * age)
                    context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)),
                                   with: .color(.white.opacity(0.7 * pow(1 - age, 1.4))), lineWidth: 10 * (1 - age) + 1.5)
                }
                // A quick push and a slow return.
                let push = phase < 0.14 ? phase / 0.14 : pow(1 - (phase - 0.14) / 0.86, 2.4)
                let side = radius * (0.5 + 0.09 * push)
                context.draw(context.resolve(Text(Image(systemName: "heart.fill")).font(.system(size: side)).foregroundStyle(.white)), at: center)
            }
        }
    }
}

// MARK: Economy

/// The same number of heartbeats then and now, each at the distance it carries.
struct EconomyPage: View {
    let before: Double, now: Double
    let text: StoryText

    var body: some View {
        FactPage(color: SportFamily.run.color, text: text, from: .bottomTrailing, to: .topLeading) {
            StoryCanvas(duration: 3) { [before, now] context, size, time in
                let beats = 10, scale = (size.width - 26) / (Double(beats) * now)
                func track(_ perBeat: Double, _ y: Double, _ label: String, _ opacity: Double) {
                    context.draw(Text(label).font(.system(size: 17, weight: .bold)).foregroundStyle(.white.opacity(opacity)), at: CGPoint(x: 0, y: y - 34), anchor: .bottomLeading)
                    for beat in 0...beats {
                        let x = 13 + Double(beat) * perBeat * scale
                        let shown = StoryCurve.easeOut(time, from: 0.3 + 0.2 * Double(beat), over: 0.25)
                        if beat > 0, shown > 0 {
                            let from = x - perBeat * scale
                            context.stroke(Path { path in
                                path.move(to: CGPoint(x: from, y: y))
                                path.addQuadCurve(to: CGPoint(x: from + (x - from) * shown, y: y), control: CGPoint(x: from + (x - from) * shown / 2, y: y - 44 * shown))
                            }, with: .color(.white.opacity(0.55 * opacity)), lineWidth: 3)
                        }
                        let r = 6.5 * shown
                        context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(opacity)))
                    }
                }
                track(before, size.height * 0.42, "10 beats then", 0.65)
                track(now, size.height * 0.82, "10 beats now", 1)
            }
        }
    }
}

// MARK: Lifted

/// A plate for every tonne.
struct LiftPage: View {
    let tonnes: Double
    let text: StoryText

    var body: some View {
        FactPage(color: Theme.Palette.sport(.strength), text: text, from: .top, to: .bottom) {
            StoryCanvas(duration: 2.6) { [tonnes] context, size, time in
                let plates = max(Int(tonnes), 1), perStack = 20, stacks = (plates + perStack - 1) / perStack
                let gap = 12.0, width = min((size.width - gap * Double(stacks - 1)) / Double(stacks), 220)
                let height = min(size.height / Double(min(plates, perStack)), 30), left = (size.width - width * Double(stacks) - gap * Double(stacks - 1)) / 2
                for plate in 0..<plates {
                    let fallen = StoryCurve.easeOut(time, from: 0.2 + 1.9 * Double(plate) / Double(plates), over: 0.35)
                    guard fallen > 0 else { continue }
                    let inset = width * 0.05 * Double((plate * 7) % 3)
                    let box = CGRect(x: left + Double(plate / perStack) * (width + gap) + inset / 2, y: size.height - Double(plate % perStack + 1) * height - (1 - fallen) * 60, width: width - inset, height: height * 0.84)
                    var c = context
                    c.opacity = fallen
                    c.fill(Path(roundedRect: box, cornerRadius: box.height * 0.35), with: .color(.white.opacity(plate % 5 == 4 ? 1 : 0.72)))
                }
            }
        }
    }
}

// MARK: Kind

/// What kind of year it was, as a race number with the habits that earned it.
struct KindPage: View {
    let review: YearReview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isIn = false

    var body: some View {
        let title = review.traits.first.map { $0.isTitle ? $0.title : "Hard to Pin Down" } ?? ""
        StoryPage {
            StoryGround.night.overlay {
                RadialGradient(colors: [Theme.Palette.form.mix(with: StoryGround.night, by: 0.25), .clear], center: UnitPoint(x: 0.2, y: 0.2), startRadius: 0, endRadius: 640)
            }
        } message: {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl * 1.5) {
                bib(title)
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    Text(review.traits.first?.isTitle == true ? "How you earned it" : "No habit won, these came closest").font(.title2.bold())
                    ForEach(review.traits.prefix(3), id: \.kind) { row($0) }
                }
            }
            .padding(.top, 60)
        }
        .onAppear {
            if reduceMotion { isIn = true } else { withAnimation(.spring(duration: 0.9, bounce: 0.35).delay(0.25)) { isIn = true } }
        }
    }

    private func bib(_ title: String) -> some View {
        VStack(spacing: 0) {
            Text("\(String(review.season.year)) season").font(.headline).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, Theme.Spacing.m)
                .background(StoryBands(progress: 1).background(StoryGround.night))
                .clipped()
            VStack(spacing: 0) {
                Text(review.volume.workouts, format: .number).font(.system(size: 104, weight: .black, design: .rounded)).tracking(-4).monospacedDigit()
                Text(review.volume.workouts == 1 ? "workout" : "workouts").font(.subheadline.weight(.semibold)).opacity(0.7)
                Text(title).font(.system(size: 32, weight: .heavy, design: .rounded)).multilineTextAlignment(.center)
                    .padding(.top, Theme.Spacing.m)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(StoryGround.night)
            .padding(.horizontal, Theme.Spacing.l).padding(.bottom, Theme.Spacing.xl)
        }
        .frame(maxWidth: 340)
        .background(.white)
        .overlay {
            // The holes for the pins.
            VStack {
                HStack { hole; Spacer(); hole }
                Spacer()
                HStack { hole; Spacer(); hole }
            }
            .padding(Theme.Spacing.m)
        }
        .clipShape(.rect(cornerRadius: Theme.Radius.m, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
        .rotationEffect(.degrees(isIn ? -3 : 9), anchor: .topLeading)
        .offset(y: isIn || reduceMotion ? 0 : -500)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var hole: some View { Circle().fill(StoryGround.night).frame(width: 9, height: 9) }

    /// The share as a bar, with a notch where it starts to name a year.
    private func row(_ trait: YearTrait) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("\(Text("\(Int((trait.share * 100).rounded())) %").font(.title3.bold()).monospacedDigit())\(Text(" " + trait.evidence).font(.subheadline.weight(.medium)))")
                .fixedSize(horizontal: false, vertical: true)
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(trait.isTitle ? Theme.Palette.form.mix(with: .white, by: 0.35) : .white.opacity(0.6))
                    .frame(width: max(proxy.size.width * trait.share * (isIn ? 1 : 0), 8))
                Rectangle().fill(.white).frame(width: 2.5, height: 16).offset(x: proxy.size.width * trait.needed, y: -4)
            }
            .frame(height: 8)
        }
        .accessibilityElement(children: .combine)
    }
}
