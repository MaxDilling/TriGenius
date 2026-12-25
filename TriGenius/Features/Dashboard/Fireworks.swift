import SwiftUI

// MARK: - Fireworks
//
// The show behind `MilestoneCelebration`: a fixed sequence of shells whose every spark is
// a function of time alone, so a frame costs its strokes and nothing is simulated or kept
// between frames. All sparks of a colour in a shell share one path.

nonisolated struct FireworkShow: Sendable {
    enum Kind: Sendable {
        /// Leaves the closing ring outwards.
        case halo
        /// A full sphere with a core in a second colour.
        case peony
        /// A tilted circle.
        case ring
        /// Slow golden streaks that hang and sink.
        case willow
    }

    struct Shell: Sendable {
        let kind: Kind
        /// When it bursts, in seconds after the ring closes.
        let burst: Double
        /// Where, as shares of the screen; the halo sits on the ring instead.
        let x: Double, y: Double
        /// How far the sparks fly, as a share of the screen's shorter side.
        let reach: Double
        /// Its share of the strongest haptic.
        let force: Double
        fileprivate let sparks: [Spark]

        /// How long the rocket climbs before it.
        var rise: Double { kind == .halo ? 0 : 0.8 }
        var life: Double { kind == .willow ? 2.9 : kind == .halo ? 1.7 : 2.1 }
        /// How fast the air slows a spark, per second.
        fileprivate var drag: Double { kind == .willow ? 1.9 : 2.7 }
        /// The speed a spark ends up sinking at, in points per second.
        fileprivate var sink: Double { kind == .willow ? 105 : 62 }
        /// The ages the trail is drawn between, back from the head.
        fileprivate var trail: [Double] {
            switch kind {
            case .willow: [0, 0.09, 0.22, 0.42]
            case .ring: [0, 0.03, 0.07, 0.13]
            case .halo, .peony: [0, 0.05, 0.12, 0.24]
            }
        }
    }

    fileprivate struct Spark: Sendable {
        /// Direction and speed, 1 being the shell's reach.
        let dx: Double, dy: Double
        let group: Int
    }

    fileprivate static let groups = 4

    let shells: [Shell]

    /// When the last spark is out.
    var end: Double { shells.map { $0.burst + $0.life }.max() ?? 0 }

    static let milestone: FireworkShow = {
        var random = SplitMix(state: 108)
        func shell(_ kind: Kind, at burst: Double, _ x: Double = 0, _ y: Double = 0,
                   reach: Double, sparks: Int, force: Double) -> Shell {
            Shell(kind: kind, burst: burst, x: x, y: y, reach: reach, force: force,
                  sparks: Self.sparks(kind, sparks, &random))
        }
        return FireworkShow(shells: [
            shell(.halo, at: 0, reach: 0.56, sparks: 140, force: 1),
            shell(.peony, at: 0.5, 0.2, 0.2, reach: 0.36, sparks: 110, force: 0.6),
            shell(.ring, at: 0.9, 0.81, 0.14, reach: 0.32, sparks: 60, force: 0.5),
            shell(.willow, at: 1.35, 0.5, 0.11, reach: 0.42, sparks: 90, force: 0.7),
            shell(.peony, at: 1.85, 0.87, 0.36, reach: 0.28, sparks: 80, force: 0.5),
            shell(.ring, at: 2.1, 0.13, 0.4, reach: 0.27, sparks: 52, force: 0.5),
            shell(.peony, at: 2.75, 0.27, 0.13, reach: 0.42, sparks: 120, force: 0.8),
            shell(.peony, at: 2.92, 0.76, 0.17, reach: 0.42, sparks: 120, force: 0.9),
            shell(.willow, at: 3.15, 0.5, 0.2, reach: 0.6, sparks: 150, force: 1),
        ])
    }()

    private static func sparks(_ kind: Kind, _ count: Int, _ random: inout SplitMix) -> [Spark] {
        let tilt = random.next(in: -0.6 ... 0.6)
        return (0 ..< count).map { i in
            let angle = 2 * .pi * (Double(i) + random.next(in: -0.3 ... 0.3)) / Double(count)
            switch kind {
            case .halo:
                let speed = random.next(in: 0.45 ... 1)
                return Spark(dx: cos(angle) * speed, dy: sin(angle) * speed, group: i % groups)
            case .ring:
                let x = cos(angle), y = sin(angle) * 0.42
                return Spark(dx: x * cos(tilt) - y * sin(tilt), dy: x * sin(tilt) + y * cos(tilt), group: i % groups)
            case .peony, .willow:
                // Evenly over a sphere, seen from the side: the rim is the densest.
                let z = random.next(in: -1 ... 1), around = random.next(in: 0 ... 2 * .pi)
                let flat = (1 - z * z).squareRoot()
                let isCore = kind == .peony && i % groups == groups - 1
                let speed = isCore ? 0.42 : random.next(in: 0.88 ... 1)
                return Spark(dx: flat * cos(around) * speed, dy: z * speed, group: i % groups)
            }
        }
    }
}

/// A seeded generator: the show was composed by eye and looks the same every time.
private nonisolated struct SplitMix {
    var state: UInt64

    mutating func next(in range: ClosedRange<Double>) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return range.lowerBound + (range.upperBound - range.lowerBound) * Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

/// Draws the show; its owner takes it off the screen once the last spark is out.
struct FireworksView: View {
    let show: FireworkShow
    let color: Color
    /// When the ring closes, `FireworkShow`'s zero.
    let zero: Date
    /// The ring the halo leaves from, in the window.
    let ring: CGRect
    @State private var origin = CGPoint.zero

    private struct Stroke {
        let path: Path
        let color: Color
        let width: Double
    }

    /// One frame's strokes: the glow is blurred as a whole, a filter per spark would be
    /// far too slow.
    private struct Frame {
        var glow: [Stroke] = []
        var lines: [Stroke] = []
    }

    var body: some View {
        let accent = color.mix(with: .white, by: 0.1), light = color.mix(with: .white, by: 0.5)
        let gold = Theme.Palette.form.mix(with: .white, by: 0.2)
        TimelineView(.animation) { timeline in
            Canvas(rendersAsynchronously: true) { context, size in
                context.blendMode = .plusLighter
                let time = timeline.date.timeIntervalSince(zero)
                var frame = Frame()
                for shell in show.shells {
                    let age = time - shell.burst
                    guard age > -shell.rise, age < shell.life else { continue }
                    let colors: [Color] = switch shell.kind {
                    case .halo: [accent, light, accent, gold]
                    case .peony: [accent, accent, light, gold]
                    case .ring: [light, accent, light, accent]
                    case .willow: [gold, gold, light, gold]
                    }
                    if age < 0 {
                        rocket(shell, age, light, &frame, size)
                    } else {
                        flash(shell, age, accent, context, size)
                        burst(shell, age, colors, &frame, size)
                    }
                }
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: 7))
                    draw(frame.glow, layer)
                }
                draw(frame.lines, context)
            }
        }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { origin = $0 }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(_ strokes: [Stroke], _ context: GraphicsContext) {
        for stroke in strokes {
            context.stroke(stroke.path, with: .color(stroke.color), style: StrokeStyle(lineWidth: stroke.width, lineCap: .round))
        }
    }

    private func center(_ shell: FireworkShow.Shell, _ size: CGSize) -> CGPoint {
        shell.kind == .halo ? CGPoint(x: ring.midX - origin.x, y: ring.midY - origin.y)
            : CGPoint(x: shell.x * size.width, y: shell.y * size.height)
    }

    private func reach(_ shell: FireworkShow.Shell, _ size: CGSize) -> Double {
        shell.reach * min(size.width, size.height, 620)
    }

    private func rocket(_ shell: FireworkShow.Shell, _ age: Double, _ color: Color, _ frame: inout Frame, _ size: CGSize) {
        let top = center(shell, size)
        let start = CGPoint(x: size.width * (0.5 + (shell.x - 0.5) * 0.55), y: size.height + 12)
        func point(_ age: Double) -> CGPoint {
            let left = max(-age, 0) / shell.rise
            let climbed = 1 - left * left
            return CGPoint(x: start.x + (top.x - start.x) * climbed, y: start.y + (top.y - start.y) * climbed)
        }
        let progress = 1 + age / shell.rise
        let alpha = 1 - pow(progress, 6)
        let steps = 9
        for i in 0 ..< steps {
            let from = age - Double(i) * 0.018, to = from - 0.018
            guard to > -shell.rise else { break }
            let left = 1 - Double(i) / Double(steps)
            let line = Path { $0.move(to: point(from)); $0.addLine(to: point(to)) }
            frame.lines.append(Stroke(path: line, color: (i == 0 ? .white : color).opacity(alpha * left * left), width: 2.6 * left + 0.4))
            if i < 3 { frame.glow.append(Stroke(path: line, color: color.opacity(alpha * left), width: 9)) }
        }
    }

    /// The light of the burst on the sky around it.
    private func flash(_ shell: FireworkShow.Shell, _ age: Double, _ color: Color, _ context: GraphicsContext, _ size: CGSize) {
        guard age < 0.55 else { return }
        let center = center(shell, size), radius = reach(shell, size) * (0.9 + age)
        let strength = pow(1 - age / 0.55, 2)
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
            with: .radialGradient(
                Gradient(colors: [color.mix(with: .white, by: 0.6).opacity(0.5 * strength), color.opacity(0.22 * strength), color.opacity(0)]),
                center: center, startRadius: 0, endRadius: radius))
    }

    private func burst(_ shell: FireworkShow.Shell, _ age: Double, _ colors: [Color], _ frame: inout Frame, _ size: CGSize) {
        let center = center(shell, size), reach = reach(shell, size)
        // Where a spark is at each of the trail's ages: out along its direction, slowing
        // with the air, and down.
        let samples = shell.trail.map { back in
            let t = max(age - back, 0), out = 1 - exp(-shell.drag * t)
            return (out: out * reach, down: shell.sink * (t - out / shell.drag))
        }
        let offset = shell.kind == .halo ? ring.width / 2 : 0
        let part = age / shell.life
        let fade = part < 0.4 ? 1 : pow(1 - (part - 0.4) / 0.6, 1.4)

        for group in 0 ..< FireworkShow.groups {
            var segments = Array(repeating: Path(), count: samples.count - 1)
            for spark in shell.sparks where spark.group == group {
                let speed = (spark.dx * spark.dx + spark.dy * spark.dy).squareRoot()
                let base = CGPoint(x: center.x + spark.dx / speed * offset, y: center.y + spark.dy / speed * offset)
                func point(_ i: Int) -> CGPoint {
                    CGPoint(x: base.x + spark.dx * samples[i].out, y: base.y + spark.dy * samples[i].out + samples[i].down)
                }
                for i in segments.indices {
                    segments[i].move(to: point(i))
                    segments[i].addLine(to: point(i + 1))
                }
            }
            // Embers flicker, each colour in its own time.
            let flicker = part < 0.5 ? 1 : 0.65 + 0.35 * sin(age * 26 + Double(group) * 1.7)
            let alpha = fade * flicker, color = colors[group]
            frame.glow.append(Stroke(path: segments[0], color: color.opacity(alpha * 0.9), width: 7))
            for i in segments.indices.reversed() {
                let left = 1 - Double(i) / Double(segments.count)
                frame.lines.append(Stroke(path: segments[i], color: color.opacity(alpha * left * left), width: 0.5 + 1.7 * left))
            }
            // White hot at first.
            if age < 0.8 {
                frame.lines.append(Stroke(path: segments[0], color: .white.opacity(0.85 * (1 - age / 0.8)), width: 1.8))
            }
        }
    }
}
