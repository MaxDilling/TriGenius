import SwiftUI

// MARK: - The squirrel
//
// A red squirrel with a runner's headband: a big round head on a small body, soft flat shapes
// in two tones, no outlines. Drawn in code from a `SquirrelPose`. Only with gamification.

nonisolated struct Squirrel {
    let pose: SquirrelPose
    var coat = Coat.red
    var band = Color.appAdaptive(light: 0x2F6FED, dark: 0x4C8BFF)

    struct Coat {
        let fur, shade: Color
        static let red = Coat(fur: .appAdaptive(light: 0xD0703A, dark: 0xDE7F48), shade: .appAdaptive(light: 0xA9532A, dark: 0xB86236))
        /// The dark brown some red squirrels have.
        static let brown = Coat(fur: .appAdaptive(light: 0x8E5B43, dark: 0x9C6950), shade: .appAdaptive(light: 0x683E2C, dark: 0x754936))
    }

    private static let cream = Color.appAdaptive(light: 0xFFE6C9, dark: 0xFFE3C2)
    private static let earInside = Color.appAdaptive(light: 0xF2B496, dark: 0xF0AE8E)
    private static let ink = Color.appAdaptive(light: 0x2B1D17, dark: 0x21150F)
    private static let blush = Color(red: 1, green: 0.42, blue: 0.36)
    static let nut = Color.appAdaptive(light: 0xE8AE55, dark: 0xF0BA66)
    private static let nutCap = Color.appAdaptive(light: 0x7A4A24, dark: 0x8F5A30)

    /// What it is drawn in, the ground at y 0.
    static let box = CGRect(x: -66, y: -92, width: 122, height: 97)

    /// Fills `rect`, which has the proportions of `box`.
    func draw(in context: GraphicsContext, rect: CGRect, facesLeft: Bool = false) {
        var c = context
        let scale = rect.width / Self.box.width
        c.translateBy(x: facesLeft ? rect.maxX : rect.minX, y: rect.minY)
        c.scaleBy(x: facesLeft ? -scale : scale, y: scale)
        c.translateBy(x: -Self.box.minX, y: -Self.box.minY)
        draw(in: c)
    }

    private func draw(in c: GraphicsContext) {
        if !pose.isCurledUp { tail(c) }
        // The front arm starts behind the body.
        c.fill(Line(pose.frontArm).outline, with: .color(coat.shade))
        torso(c)
        if pose.reachesAround { c.fill(Line(Array(pose.frontArm.dropFirst())).outline, with: .color(coat.shade)) }
        // Between the paws, the front one is drawn before it below.
        if let acorn = pose.acorn { Self.acorn(in: c, at: CGPoint(x: acorn.x, y: acorn.y), angle: .degrees(acorn.angle)) }
        c.fill(Line(pose.backArm).outline, with: .color(coat.shade))
        for paw in [pose.backArm, pose.frontArm].compactMap(\.last) {
            c.fill(Path(ellipseIn: CGRect(x: paw.x - 4.7, y: paw.y - 4.7, width: 9.4, height: 9.4)), with: .color(coat.shade))
        }
        if pose.isCurledUp { tail(c) }
        head(c)
    }

    // MARK: Body

    /// A plume with a lighter streak along it and a cream patch in its curl.
    private func tail(_ c: GraphicsContext) {
        c.fill(Line(pose.tail).outline, with: .color(coat.shade))
        func inner(_ knots: ArraySlice<SquirrelPose.Knot>, _ width: [Double]) -> Path {
            Line(zip(knots, width).map { ($0.x, $0.y, $0.r * $1) }).outline
        }
        c.fill(inner(pose.tail[1...6], [0.32, 0.5, 0.58, 0.62, 0.62, 0.3]), with: .color(coat.fur))
        c.fill(inner(pose.tail[4...7], [0.3, 0.62, 0.62, 0.45]), with: .color(Self.cream))
    }

    private func torso(_ c: GraphicsContext) {
        leg(c, pose.frontLeg)
        let body = Line(pose.body).outline
        c.fill(body, with: .color(coat.fur))
        var inside = c
        inside.clip(to: body)
        if !pose.isCurledUp {
            inside.fill(Line(pose.body.map { ($0.x + 0.36 * $0.r, $0.y + 2, $0.r * 0.7) }).outline, with: .color(Self.cream))
        }
        // The head's shadow keeps the cream of the chin and of the belly apart.
        inside.fill(Self.skull.applying(headPlace.translatedBy(x: 0, y: 3)), with: .color(coat.shade.opacity(0.35)))
        // The thigh, set off against the body.
        inside.fill(Line(pose.backLeg.line).outline.offsetBy(dx: 1.2, dy: -0.8), with: .color(coat.shade))
        leg(c, pose.backLeg)
    }

    private func leg(_ c: GraphicsContext, _ leg: SquirrelPose.Leg) {
        c.fill(Line(leg.line).outline, with: .color(coat.fur))
        let foot = Path(roundedRect: CGRect(x: -11, y: -3.8, width: 22, height: 7.6), cornerRadius: 3.8)
        c.fill(foot.applying(.init(translationX: leg.foot.x, y: leg.foot.y).rotated(by: leg.foot.angle * .pi / 180)), with: .color(coat.shade))
    }

    // MARK: Head

    private static let skull = Path(roundedRect: CGRect(x: -22.5, y: -18, width: 45, height: 36.5), cornerRadius: 17.8, style: .continuous)

    private var headPlace: CGAffineTransform {
        CGAffineTransform(translationX: pose.head.x, y: pose.head.y).rotated(by: pose.tilt * .pi / 180)
    }

    private func head(_ context: GraphicsContext) {
        var c = context
        c.concatenate(headPlace)
        for (side, ear) in zip([-1.0, 1], Self.ears) {
            var c = c
            c.translateBy(x: 12.5 * side, y: -11)
            c.rotate(by: .degrees(48 * side * pose.sorrow))
            c.translateBy(x: -12.5 * side, y: 11)
            c.fill(ear.ear, with: .color(coat.fur))
            c.fill(ear.tuft, with: .color(coat.shade))
            c.fill(ear.inside, with: .color(Self.earInside))
        }
        c.fill(Self.skull, with: .color(coat.fur))

        // The face sits where the head is turned to.
        let x = 3.2 * pose.turn
        var inside = c
        inside.clip(to: Self.skull)
        inside.fill(Path(ellipseIn: CGRect(x: x - 13, y: 2.5, width: 26, height: 22)), with: .color(Self.cream))
        let headband = Path { path in
            path.move(to: CGPoint(x: -24, y: -6))
            path.addQuadCurve(to: CGPoint(x: 24, y: -6), control: CGPoint(x: x, y: -14.5))
        }
        inside.stroke(headband, with: .color(band), lineWidth: 6)
        inside.fill(Path(ellipseIn: CGRect(x: x - 2.4, y: -12.8, width: 4.8, height: 4.8)), with: .color(Self.cream))
        for side in [-15.0, 15] {
            inside.fill(Path(ellipseIn: CGRect(x: x + side - 3.6, y: 5, width: 7.2, height: 4.8)), with: .color(Self.blush.opacity(0.45)))
        }
        for side in [-10.0, 10] {
            eye(c, x: x + side)
            if pose.sorrow > 0 { droop(c, x: x + side, side: side.sign == .minus ? -1 : 1) }
        }
        mouth(c, x: x)
    }

    /// Rounded, with the dark tuft of a red squirrel at its tip.
    private static let ears = [-1.0, 1].map { side in
        (ear: Line([(12.5 * side, -11, 8), (13.5 * side, -18, 6.4), (15 * side, -24.5, 3)]).outline,
         tuft: Line([(14.6 * side, -22.5, 3.3), (16 * side, -28, 3), (18.2 * side, -32.5, 1.5)]).outline,
         inside: Line([(12.6 * side, -12, 4.8), (13.4 * side, -17, 3.4), (14 * side, -20, 1.6)]).outline)
    }

    private func eye(_ c: GraphicsContext, x: Double) {
        let closed = max(pose.lid, min(max(pose.joy - 0.45, 0) / 0.12, 1))
        guard closed < 0.85 else {
            // A bow when it sleeps, an arch when it laughs.
            let bend = pose.joy > 0.45 ? -5.5 * max(pose.joy - 0.5, 0) / 0.5 : 4
            let lid = Path { path in
                path.move(to: CGPoint(x: x - 4, y: 1.5 - bend * 0.2))
                path.addQuadCurve(to: CGPoint(x: x + 4, y: 1.5 - bend * 0.2), control: CGPoint(x: x, y: 1.5 + bend))
            }
            return c.stroke(lid, with: .color(Self.ink), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        let open = 1 - closed
        func dot(_ dx: Double, _ dy: Double, _ width: Double, _ height: Double, _ color: Color) {
            c.fill(Path(ellipseIn: CGRect(x: x + dx - width / 2, y: 0.8 + (dy - height / 2) * open, width: width, height: height * open)), with: .color(color))
        }
        dot(0, 0, 8.2, 10.4, Self.ink)
        dot(1.2, -2.2, 3.4, 3.4, .white)
        dot(-1.4, 2.4, 1.6, 1.6, .white.opacity(0.8))
    }

    /// The lid falling over the outer corner of the eye.
    private func droop(_ c: GraphicsContext, x: Double, side: Double) {
        let inner = CGPoint(x: x - 5.4 * side, y: -5.4), outer = CGPoint(x: x + 5.8 * side, y: -5.4 + 6.4 * pose.sorrow)
        let lid = Path { path in
            path.move(to: inner)
            path.addQuadCurve(to: outer, control: CGPoint(x: x + 1.5 * side, y: -4.6))
            path.addLine(to: CGPoint(x: x + 5.8 * side, y: -5.6))
            path.closeSubpath()
        }
        // Only over the eye: the headband is right above it.
        var eye = c
        eye.clip(to: Path(ellipseIn: CGRect(x: x - 4.6, y: -4.9, width: 9.2, height: 11.4)))
        eye.fill(lid, with: .color(coat.fur))
        let edge = Path { path in
            path.move(to: inner)
            path.addQuadCurve(to: outer, control: CGPoint(x: x + 1.5 * side, y: -4.6))
        }
        c.stroke(edge, with: .color(coat.shade), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
    }

    private func mouth(_ c: GraphicsContext, x: Double) {
        let nose = Path(roundedRect: CGRect(x: x - 2.8, y: 4.2, width: 5.6, height: 4), cornerRadius: 2)
        guard pose.sorrow < 0.5 else {
            let frown = Path { path in
                path.move(to: CGPoint(x: x - 4, y: 13.4))
                path.addQuadCurve(to: CGPoint(x: x + 4, y: 13.4), control: CGPoint(x: x, y: 13.4 - 5 * pose.sorrow))
            }
            c.stroke(frown, with: .color(Self.ink), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
            return c.fill(nose, with: .color(Self.ink))
        }
        let joy = pose.joy, half = 4.4 + 1.2 * joy, corner = 9.4 - 0.4 * joy
        // The upper lip is the smile's "w", whatever the mouth does below it.
        let mouth = Path { path in
            path.move(to: CGPoint(x: x - half, y: corner))
            path.addQuadCurve(to: CGPoint(x: x, y: 9.2), control: CGPoint(x: x - half * 0.55, y: 12.4 - 1.6 * joy))
            path.addQuadCurve(to: CGPoint(x: x + half, y: corner), control: CGPoint(x: x + half * 0.55, y: 12.4 - 1.6 * joy))
            if joy > 0 {
                path.addCurve(to: CGPoint(x: x - half, y: corner), control1: CGPoint(x: x + half * 0.75, y: 11 + 7.5 * joy),
                              control2: CGPoint(x: x - half * 0.75, y: 11 + 7.5 * joy))
            }
        }
        if joy > 0 {
            c.fill(mouth, with: .color(Self.ink))
            var inside = c
            inside.clip(to: mouth)
            inside.fill(Path(ellipseIn: CGRect(x: x - 3.6, y: 13.4, width: 7.2, height: 5)), with: .color(Self.blush))
        }
        c.fill(Path(roundedRect: CGRect(x: x - 1.9, y: 9.4, width: 3.8, height: 3.4), cornerRadius: 1.1), with: .color(.white))
        c.stroke(mouth, with: .color(Self.ink), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
        c.fill(nose, with: .color(Self.ink))
    }

    // MARK: Acorn

    private static let nutShape = Path { path in
        path.move(to: CGPoint(x: -6.3, y: -2))
        path.addCurve(to: CGPoint(x: 0, y: 10.5), control1: CGPoint(x: -6.6, y: 5), control2: CGPoint(x: -2.5, y: 8.3))
        path.addCurve(to: CGPoint(x: 6.3, y: -2), control1: CGPoint(x: 2.5, y: 8.3), control2: CGPoint(x: 6.6, y: 5))
        path.closeSubpath()
    }

    /// About 15 wide and 21 high at `scale` 1, upright around its cap.
    static func acorn(in context: GraphicsContext, at point: CGPoint, angle: Angle = .zero, scale: Double = 1) {
        var c = context
        c.translateBy(x: point.x, y: point.y)
        c.rotate(by: angle)
        c.scaleBy(x: scale, y: scale)
        c.fill(nutShape, with: .color(nut))
        let round = StrokeStyle(lineWidth: 2.2, lineCap: .round)
        c.stroke(Path { $0.addLines([CGPoint(x: 0, y: -7), CGPoint(x: 1, y: -10)]) }, with: .color(nutCap), style: round)
        c.fill(Path(roundedRect: CGRect(x: -7.6, y: -8, width: 15.2, height: 7.6), cornerRadii: .init(topLeading: 6, bottomLeading: 3, bottomTrailing: 3, topTrailing: 6)), with: .color(nutCap))
        c.stroke(Path { $0.addLines([CGPoint(x: 2.8, y: 1.6), CGPoint(x: 2.2, y: 4.2)]) }, with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
    }
}

// MARK: - Shapes

/// A rounded line of changing thickness through its knots.
private nonisolated struct Line {
    typealias Knot = SquirrelPose.Knot
    let knots: [Knot]
    /// Along a Catmull-Rom curve through the knots.
    let points: [Knot]

    init(_ knots: [Knot]) {
        self.knots = knots
        var points: [Knot] = []
        for i in knots.indices.dropLast() {
            let k = [knots[max(i - 1, 0)], knots[i], knots[i + 1], knots[min(i + 2, knots.count - 1)]]
            for step in 0..<10 {
                let t = Double(step) / 10
                func at(_ value: (Knot) -> Double) -> Double {
                    let v = k.map(value)
                    return 0.5 * (2 * v[1] + (v[2] - v[0]) * t + (2 * v[0] - 5 * v[1] + 4 * v[2] - v[3]) * t * t
                        + (3 * v[1] - v[0] - 3 * v[2] + v[3]) * t * t * t)
                }
                points.append((at(\.x), at(\.y), max(at(\.r), 0)))
            }
        }
        self.points = points + knots.suffix(1)
    }

    /// Both edges, where circles along the line would touch them: with the thickness changing,
    /// that is not square to it.
    private var band: Path {
        var front: [CGPoint] = [], back: [CGPoint] = []
        for (i, p) in points.enumerated() {
            let a = points[max(i - 1, 0)], b = points[min(i + 1, points.count - 1)], d = max(hypot(b.x - a.x, b.y - a.y), 0.001)
            let along = (x: (b.x - a.x) / d, y: (b.y - a.y) / d), lean = min(max((a.r - b.r) / d, -0.95), 0.95), out = (1 - lean * lean).squareRoot()
            front.append(CGPoint(x: p.x + (along.y * out + along.x * lean) * p.r, y: p.y + (along.y * lean - along.x * out) * p.r))
            back.append(CGPoint(x: p.x + (along.x * lean - along.y * out) * p.r, y: p.y + (along.x * out + along.y * lean) * p.r))
        }
        return Path { path in
            path.addLines(front + back.reversed())
            path.closeSubpath()
        }
    }

    /// Round at both ends, and at the knots, where a tight bend would fold the edges over each other.
    var outline: Path {
        knots.filter { $0.r > 0.7 }.reduce(band) { path, k in
            path.union(Path(ellipseIn: CGRect(x: k.x - k.r, y: k.y - k.r, width: 2 * k.r, height: 2 * k.r)))
        }.resolved
    }
}

private nonisolated extension Path {
    /// The outline of what unions and cuts left. Unresolved, every use of the path runs
    /// all of them again, several times per frame drawn.
    var resolved: Path { Path(cgPath) }
}
