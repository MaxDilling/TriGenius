import SwiftUI

// MARK: - The squirrel
//
// A red squirrel in a racing singlet: flat shapes, one light from the front and above, an
// open, friendly face. Drawn in code from a `SquirrelPose`; what differs between two of them is
// the whole body. Only with gamification.

nonisolated struct Squirrel {
    let pose: SquirrelPose
    var coat = Coat.red
    var singlet = Singlet.blue

    struct Coat {
        let fur, shade, far: Color
        static let red = Coat(fur: .appAdaptive(light: 0xC4562A, dark: 0xD4622F), shade: .appAdaptive(light: 0x93401F, dark: 0xA04622),
                              far: .appAdaptive(light: 0x7D3219, dark: 0x86391C))
        /// The dark brown some red squirrels have.
        static let brown = Coat(fur: .appAdaptive(light: 0x7A4632, dark: 0x8A5340), shade: .appAdaptive(light: 0x56301F, dark: 0x633A2A),
                                far: .appAdaptive(light: 0x472618, dark: 0x4F2C1E))
    }

    struct Singlet {
        let cloth, shade, hem: Color
        static let blue = Singlet(cloth: .appAdaptive(light: 0x2458D8, dark: 0x3C74F0), shade: .appAdaptive(light: 0x1A409F, dark: 0x2A55BC),
                                  hem: .appAdaptive(light: 0xF2B632, dark: 0xF7C24A))
    }

    private static let cream = Color.appAdaptive(light: 0xF7E6CD, dark: 0xF5E2C6)
    private static let ink = Color.appAdaptive(light: 0x24161A, dark: 0x1D1114)

    /// What it is drawn in, the ground at y 200, room for the ears above.
    static let box = CGRect(x: -18, y: -30, width: 250, height: 236)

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
        leg(c, pose.farLeg, isNear: false)
        arm(c, pose.farArm, isNear: false)
        tail(c)
        torso(c)
        if let acorn = pose.acorn { Self.acorn(in: c, at: CGPoint(x: acorn.x, y: acorn.y), angle: .degrees(acorn.angle)) }
        head(c)
        leg(c, pose.nearLeg, isNear: true)
        arm(c, pose.nearArm, isNear: true)
    }

    /// The shape, darker where it turns away from the light.
    private static func fill(_ c: GraphicsContext, _ shape: Path, _ color: Color, _ shade: Color, depth: Double) {
        c.fill(shape, with: .color(color))
        var inside = c
        inside.clip(to: shape)
        let around = Path(shape.boundingRect.insetBy(dx: -2 * depth, dy: -2 * depth))
        inside.fill(around.subtracting(shape.offsetBy(dx: depth, dy: -0.55 * depth)).resolved, with: .color(shade))
    }

    // MARK: Body

    private func tail(_ c: GraphicsContext) {
        let line = Line(pose.tail)
        let plume = line.outline
        // Strands of fur leaving its back, swept towards the tip.
        var whole = plume
        for (at, length) in [(0.26, 6.0), (0.42, 9), (0.58, 8)] {
            whole.addPath(Line([line.edge(at, out: -9, r: 6), line.edge(at + 0.09, out: -5, r: 6), line.edge(at + 0.17, out: length, r: 0)]).outline)
        }
        c.fill(whole, with: .color(coat.shade))
        var inside = c
        inside.clip(to: plume)
        inside.fill(plume.offsetBy(dx: 15, dy: -8), with: .color(coat.fur))
    }

    private func torso(_ c: GraphicsContext) {
        let line = Line(pose.torso), body = line.outline, count = line.points.count
        Self.fill(c, body, coat.fur, coat.shade, depth: 9)
        var inside = c
        inside.clip(to: body)
        let belly = stride(from: 0, to: count, by: 3).map { i in line.edge(Double(i) / Double(count - 1), out: 0, r: line.points[i].r * 0.46) }
        inside.fill(Line(belly).outline, with: .color(Self.cream))
        let top = count / 10, bottom = count * 64 / 100
        let shirt = line.band(top...bottom)
        inside.fill(shirt, with: .color(singlet.shade))
        var cloth = inside
        cloth.clip(to: shirt)
        cloth.fill(body.offsetBy(dx: 9, dy: -5), with: .color(singlet.cloth))
        inside.fill(line.band((bottom - 2)...(bottom + 1)), with: .color(singlet.hem))
    }

    private func leg(_ c: GraphicsContext, _ leg: SquirrelPose.Leg, isNear: Bool) {
        let limb = Line(leg.leg).outline, foot = Line(leg.foot).outline
        guard isNear else { return c.fill(limb.union(foot).resolved, with: .color(coat.far)) }
        c.fill(foot, with: .color(coat.fur))
        if let toe = leg.foot.last, let ball = leg.foot.dropLast().last {
            let angle = atan2(toe.y - ball.y, toe.x - ball.x)
            for side in [-2.0, 2.2] {
                let gap = Path { path in
                    path.move(to: CGPoint(x: toe.r, y: side))
                    path.addLine(to: CGPoint(x: -6, y: side))
                }
                c.stroke(gap.applying(.init(translationX: toe.x, y: toe.y).rotated(by: angle)), with: .color(coat.shade),
                         style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
        }
        Self.fill(c, limb, coat.fur, coat.shade, depth: 8)
    }

    /// From the wrist, along x: where each finger starts, bends and ends.
    private static let openHand: [[SquirrelPose.Knot]] = [[(0, -3.5, 3.4), (8, -7, 2.5), (14, -7.3, 1.7)], [(0, -0.5, 3.4), (10, -2, 2.5), (17, -0.5, 1.7)],
                                                          [(0, 2.5, 3.4), (9, 3.5, 2.5), (15, 5, 1.7)], [(0, 3.5, 3.4), (5, 7.5, 2.5), (8, 11, 1.7)]]
    private static let grip: [[SquirrelPose.Knot]] = [[(0, -3.5, 3.4), (8, -7, 2.5), (14, -5, 1.7)], [(0, -0.5, 3.4), (10, -2, 2.5), (17, 1, 1.7)],
                                                      [(0, 2.5, 3.4), (9, 3.5, 2.5), (15, 5, 1.7)], [(0, 3.5, 3.4), (5, 7.5, 2.5), (8, 11, 1.7)]]

    private func arm(_ c: GraphicsContext, _ arm: SquirrelPose.Arm, isNear: Bool) {
        guard let wrist = arm.line.last else { return }
        let place = CGAffineTransform(translationX: wrist.x, y: wrist.y).rotated(by: arm.fingers * .pi / 180)
        let shape = (pose.acorn == nil ? Self.openHand : Self.grip).reduce(Line(arm.line).outline) { $0.union(Line($1).outline.applying(place)) }.resolved
        if isNear { Self.fill(c, shape, coat.fur, coat.shade, depth: 3.4) } else { c.fill(shape, with: .color(coat.far)) }
    }

    // MARK: Head

    /// Around the neck, the nose to the right.
    private static let skull = Path.outline("-9,9 -20,-6 -21,-24 -12,-38 4,-43 19,-39 29,-30 37,-22 40,-14 37,-4 28,5 15,11 2,14")
    private static let muzzle = Path.outline("50,-17 37,-16 28,-12 20,-6 13,4 10,20 50,20")
    private static let nose = Path.outline("33.5,-22 38,-23.5 42.5,-20 40.5,-15.5 36.5,-16.5")
    private static let closedEye = Path.outline("7.5,-21.5 14.5,-17 21.5,-20.5", isClosed: false)
    private static let ear = Path.outline("*-13,9 -12.5,-3 -9,-14 -3,-22.5 4,-17.5 9,-7 *12,9")
    private static let earInside = Path.outline("*-0.5,-16.5 -4,-9 -3.5,-1 1,2 5,-2 4,-10")
    /// The long winter hair at the tip of a red squirrel's ear, bent back, with a strand loose behind.
    private static let tuft = Path.outline("*-10,-11 -11.5,-18 *-15.5,-25 *-11.5,-24 -13.5,-31 *-20.5,-39.5 -8,-34 0,-27 *3,-18.5 -3.5,-17.5")

    private func head(_ context: GraphicsContext) {
        var c = context
        c.translateBy(x: pose.neck.x, y: pose.neck.y)
        c.rotate(by: .degrees(pose.tilt))
        func placed(_ x: Double, _ y: Double, _ turn: Double) -> CGAffineTransform {
            CGAffineTransform(translationX: x, y: y).rotated(by: turn * .pi / 180)
        }
        let far = placed(8, -37, pose.ears + 12), near = placed(-5, -32, pose.ears)
        c.fill(Self.tuft.applying(far), with: .color(coat.shade))
        c.fill(Self.ear.applying(far), with: .color(coat.fur.mix(with: coat.shade, by: 0.55)))
        c.fill(Self.tuft.applying(near), with: .color(coat.shade))
        // One shape with the skull, so that no edge parts them.
        Self.fill(c, Self.skull.union(Self.ear.applying(near)).resolved, coat.fur, coat.shade, depth: 7)
        // The ear is too narrow for as much shade.
        c.fill(Self.ear.intersection(Self.ear.offsetBy(dx: 4, dy: 0)).intersection(Path(CGRect(x: -20, y: -30, width: 40, height: 28))).applying(near), with: .color(coat.fur))
        c.fill(Self.earInside.applying(near), with: .color(coat.shade))
        var inside = c
        inside.clip(to: Self.skull)
        inside.fill(Self.muzzle, with: .color(Self.cream))
        c.fill(Self.nose, with: .color(Self.ink))
        eye(c)
        let mouth = Path.outline("36.5,-10 33,-5.5 27.5,\(-4.5 - 0.5 * pose.smile) 23,\(-7 - 3 * pose.smile)", isClosed: false)
        c.stroke(mouth, with: .color(Self.ink), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))
    }

    /// Round and open, without a lid or a brow: a line above it makes the whole animal look angry.
    private func eye(_ c: GraphicsContext) {
        guard pose.lid < 0.9 else {
            return c.stroke(Self.closedEye, with: .color(Self.ink), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
        }
        func oval(_ width: Double, _ height: Double, x: Double = 15, y: Double = -22) -> Path {
            Path(ellipseIn: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height))
        }
        let open = 1 - pose.lid
        c.fill(oval(15.6, 17.2 * open, x: 14.8), with: .color(Self.cream))
        c.fill(oval(13, 14.5 * open), with: .color(Self.ink))
        c.fill(oval(4.6, 4.6 * open, x: 17.4, y: -22 - 3.2 * open), with: .color(.white))
    }

    // MARK: Acorn

    private static let nut = Path.outline("-11.5,-2 -12,8 -6,18.5 *0,24 6,18.5 12,8 11.5,-2")
    private static let cup = Path.outline("*-15.5,1 -14,-9 0,-15 14,-9 *15.5,1 0,4")
    private static let stalk = Line([(0, -12.5, 2.5), (1, -17, 2), (4.5, -22, 2)]).outline

    /// About 31 wide and 48 high at `scale` 1, upright around its cup.
    static func acorn(in context: GraphicsContext, at point: CGPoint, angle: Angle = .zero, scale: Double = 1) {
        var c = context
        c.translateBy(x: point.x, y: point.y)
        c.rotate(by: angle)
        c.scaleBy(x: scale, y: scale)
        fill(c, nut, .appAdaptive(light: 0xE0A24A, dark: 0xE8AE58), .appAdaptive(light: 0xB87A2E, dark: 0xC08537), depth: 5.5)
        let brown = Color.appAdaptive(light: 0x6B4023, dark: 0x7D4D2B)
        c.fill(cup, with: .color(brown))
        c.fill(stalk, with: .color(brown))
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

    /// Square to the line at a point, towards the front of an upright body.
    private func normal(_ i: Int) -> CGVector {
        let a = points[max(i - 1, 0)], b = points[min(i + 1, points.count - 1)], d = max(hypot(b.x - a.x, b.y - a.y), 0.001)
        return CGVector(dx: (b.y - a.y) / d, dy: -(b.x - a.x) / d)
    }

    /// A knot beside the line at a share of its length, `out` from its front edge.
    func edge(_ at: Double, out: Double, r: Double) -> Knot {
        let i = min(max(Int(at * Double(points.count - 1)), 0), points.count - 1), n = normal(i), p = points[i]
        return (p.x + n.dx * (p.r + out), p.y + n.dy * (p.r + out), r)
    }

    /// Both edges of a stretch of the line, `wider` than it is.
    func band(_ range: ClosedRange<Int>, wider: Double = 6) -> Path {
        var front: [CGPoint] = [], back: [CGPoint] = []
        for i in range {
            let p = points[i], n = normal(i), w = p.r + wider
            front.append(CGPoint(x: p.x + n.dx * w, y: p.y + n.dy * w))
            back.append(CGPoint(x: p.x - n.dx * w, y: p.y - n.dy * w))
        }
        return Path { path in
            path.addLines(front + back.reversed())
            path.closeSubpath()
        }
    }

    /// Round at both ends, and at the knots, where a tight bend would fold the edges over each other.
    var outline: Path {
        knots.filter { $0.r > 0.7 }.reduce(band(0...(points.count - 1), wider: 0)) { path, k in
            path.union(Path(ellipseIn: CGRect(x: k.x - k.r, y: k.y - k.r, width: 2 * k.r, height: 2 * k.r)))
        }.resolved
    }
}

private nonisolated extension Path {
    /// The outline of what unions and cuts left. Unresolved, every use of the path runs
    /// all of them again, several times per frame drawn.
    var resolved: Path { Path(cgPath) }

    /// A curve through "x,y x,y *x,y"; a star makes a corner.
    static func outline(_ drawing: String, isClosed: Bool = true) -> Path {
        let points = drawing.split(separator: " ").map { word in
            let numbers = word.drop { $0 == "*" }.split(separator: ",").compactMap { Double($0) }
            return (at: CGPoint(x: numbers[0], y: numbers[1]), isCorner: word.hasPrefix("*"))
        }
        let count = points.count
        /// A third of the way along the curve's direction at a point, short enough not to overshoot.
        func handle(_ i: Int, within length: Double) -> CGVector {
            if points[i].isCorner || (!isClosed && (i == 0 || i == count - 1)) { return .zero }
            let a = points[(i + count - 1) % count].at, b = points[(i + 1) % count].at
            let v = CGVector(dx: (b.x - a.x) / 6, dy: (b.y - a.y) / 6), size = max(hypot(v.dx, v.dy), 0.001)
            let fit = min(1, length * 0.42 / size)
            return CGVector(dx: v.dx * fit, dy: v.dy * fit)
        }
        return Path { path in
            path.move(to: points[0].at)
            for i in 0..<(isClosed ? count : count - 1) {
                let j = (i + 1) % count, a = points[i].at, b = points[j].at, length = hypot(b.x - a.x, b.y - a.y)
                let u = handle(i, within: length), v = handle(j, within: length)
                path.addCurve(to: b, control1: CGPoint(x: a.x + u.dx, y: a.y + u.dy), control2: CGPoint(x: b.x - v.dx, y: b.y - v.dy))
            }
            if isClosed { path.closeSubpath() }
        }
    }
}
