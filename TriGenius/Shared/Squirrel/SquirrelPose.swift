import Foundation

// MARK: - The squirrel's poses
//
// What a `Squirrel` is drawn from, turned to the right, the ground at y 0. Lines are knots:
// x, y and half the thickness there. Two poses with as many knots in each line can be blended.

nonisolated struct SquirrelPose {
    typealias Knot = (x: Double, y: Double, r: Double)

    /// From the hip to the ankle, and the middle of the foot.
    struct Leg {
        var line: [Knot]
        var foot: (x: Double, y: Double, angle: Double)
    }

    /// From the root to the tip.
    var tail: [Knot]
    /// From the neck to the seat.
    var body: [Knot]
    var head: CGPoint
    /// Clockwise, in degrees.
    var tilt = 0.0
    /// How far the face is turned to the side.
    var turn = 1.0
    /// On the side of the tail, and on the side it is turned to.
    var backLeg: Leg, frontLeg: Leg
    /// From the shoulder to the paw.
    var backArm: [Knot], frontArm: [Knot]
    var acorn: (x: Double, y: Double, angle: Double)?
    /// 0 is a wide open eye, 1 a closed one.
    var lid = 0.0
    /// From a smile to a laugh with the eyes shut.
    var joy = 0.0
    /// The ears hang, the eyes droop at the outside and the mouth turns down.
    var sorrow = 0.0
    /// The tail lies around the body instead of standing behind it.
    var isCurledUp = false
    /// The front arm comes round from behind the body, from the elbow on before the belly.
    var reachesAround = false

    /// This pose on its way to another.
    func blended(to other: SquirrelPose, by t: Double) -> SquirrelPose {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        func mix(_ a: Knot, _ b: Knot) -> Knot { (mix(a.x, b.x), mix(a.y, b.y), mix(a.r, b.r)) }
        func mix(_ a: [Knot], _ b: [Knot]) -> [Knot] { zip(a, b).map { mix($0, $1) } }
        func mix(_ a: Leg, _ b: Leg) -> Leg {
            Leg(line: mix(a.line, b.line), foot: (mix(a.foot.x, b.foot.x), mix(a.foot.y, b.foot.y), mix(a.foot.angle, b.foot.angle)))
        }
        var held = acorn
        if let a = acorn, let b = other.acorn { held = (mix(a.x, b.x), mix(a.y, b.y), mix(a.angle, b.angle)) }
        return SquirrelPose(tail: mix(tail, other.tail), body: mix(body, other.body),
                            head: CGPoint(x: mix(head.x, other.head.x), y: mix(head.y, other.head.y)),
                            tilt: mix(tilt, other.tilt), turn: mix(turn, other.turn),
                            backLeg: mix(backLeg, other.backLeg), frontLeg: mix(frontLeg, other.frontLeg),
                            backArm: mix(backArm, other.backArm), frontArm: mix(frontArm, other.frontArm),
                            acorn: held, lid: mix(lid, other.lid), joy: mix(joy, other.joy), sorrow: mix(sorrow, other.sorrow),
                            isCurledUp: isCurledUp, reachesAround: reachesAround)
    }
}

nonisolated extension SquirrelPose {
    /// Sitting up with its acorn in both paws.
    static let ready = SquirrelPose(
        tail: [(-10, -7, 6), (-27, -9, 11), (-40, -24, 15.5), (-42, -44, 17), (-36, -62, 15.5), (-41, -75, 11), (-51, -76, 7), (-56, -69, 4)],
        body: [(7, -42, 10), (6, -32, 15), (3, -20, 18.5), (2, -17, 17.5)], head: CGPoint(x: 8, y: -54), tilt: 3,
        backLeg: Leg(line: [(-8, -14.5, 12.5), (-6, -8, 7)], foot: (-5, -3.8, 0)),
        frontLeg: Leg(line: [(12, -13, 9), (15, -8, 6)], foot: (18, -3.8, 0)),
        backArm: [(-5, -32, 4.6), (-7, -23, 4.4), (2.5, -20, 4)], frontArm: [(18, -32, 4.6), (22, -23, 4.4), (15.5, -20, 4)],
        acorn: (9, -24, 0), reachesAround: true)

    /// The week's acorn held up.
    static let proud = SquirrelPose(
        tail: ready.tail, body: ready.body, head: CGPoint(x: 5, y: -54), tilt: -6,
        backLeg: ready.backLeg, frontLeg: ready.frontLeg,
        backArm: [(-5, -33, 4.6), (-8, -23, 4.4), (3, -20, 4)], frontArm: [(17, -32, 4.6), (32, -32, 4.4), (39, -45, 4)],
        acorn: (41, -57, 10), joy: 1)

    /// Rolled up asleep, its tail around it.
    static let resting = SquirrelPose(
        tail: [(-46, -9, 5), (-38, -12, 10), (-26, -14, 13), (-13, -14, 13), (-1, -12.5, 11.5), (7, -12.5, 8.5), (12, -16, 6), (15, -19, 4)],
        body: [(18, -20, 15), (2, -25, 19), (-16, -25, 20), (-28, -19, 17)], head: CGPoint(x: 33, y: -21), tilt: 8,
        backLeg: Leg(line: [(-22, -21, 15), (-10, -8, 6)], foot: (-14, -7, 0)),
        frontLeg: Leg(line: [(-6, -12, 8), (-4, -8, 6)], foot: (-8, -7, 0)),
        backArm: [(16, -14, 4.6), (22, -7, 4.4), (30, -4, 4)], frontArm: [(26, -14, 4.6), (32, -7, 4.4), (40, -4, 4)],
        lid: 1, isCurledUp: true)

    /// Its paws in its lap, the acorn beside it.
    static let waiting = SquirrelPose(
        tail: ready.tail, body: ready.body, head: CGPoint(x: 7, y: -53), tilt: -5,
        backLeg: ready.backLeg, frontLeg: ready.frontLeg,
        backArm: [(-5, -32, 4.6), (-6, -22, 4.4), (5, -17.5, 4)], frontArm: [(18, -32, 4.6), (21, -22, 4.4), (12, -17.5, 4)],
        acorn: (40, -7.5, 62), reachesAround: true)

    /// Slumped, the tail hanging, looking at the acorn it didn't get to put away.
    static let sad = SquirrelPose(
        tail: [(-10, -7, 6), (-26, -9, 11), (-38, -22, 15), (-41, -38, 15.5), (-48, -48, 13), (-55, -45, 10), (-58.5, -36, 7), (-60, -28, 4)],
        body: [(9, -38, 10), (7, -29, 15), (3, -19, 18.5), (2, -17, 17.5)], head: CGPoint(x: 11, y: -48), tilt: 8, turn: 0.8,
        backLeg: ready.backLeg, frontLeg: ready.frontLeg,
        backArm: [(-4, -29, 4.6), (-5, -20, 4.4), (6, -14.5, 4)], frontArm: [(20, -29, 4.6), (22, -20, 4.4), (14, -14.5, 4)],
        acorn: (40, -7.5, 62), sorrow: 1, reachesAround: true)

    /// Hopping along with an acorn in its paws.
    static let carrying = SquirrelPose(
        tail: [(-12, -10, 6), (-28, -11, 11), (-42, -24, 15.5), (-46, -43, 17), (-42, -61, 15.5), (-47, -74, 10.5), (-55, -74, 6.5), (-58, -68, 3.5)],
        body: [(11, -43, 10), (8, -33, 15), (2, -22, 18), (0, -19, 17)], head: CGPoint(x: 14, y: -55), tilt: 4, turn: 1.4,
        backLeg: Leg(line: [(-10, -15, 12), (-8, -8, 7)], foot: (-6, -3.8, 0)),
        frontLeg: Leg(line: [(10, -14, 9), (13, -8, 6)], foot: (17, -3.8, 0)),
        backArm: [(-1, -33, 4.6), (4, -22, 4.4), (17, -20, 4)], frontArm: [(22, -33, 4.6), (32, -28, 4.4), (31, -20, 4)],
        acorn: (24, -25, 6))

    /// Setting it down in front of itself.
    static let placing = SquirrelPose(
        tail: [(-16, -12, 6), (-32, -15, 11), (-44, -30, 15.5), (-45, -50, 17), (-37, -67, 14.5), (-41, -79, 10), (-50, -80, 6.5), (-55, -74, 3.5)],
        body: [(17, -33, 10), (10, -27, 15), (0, -20, 18), (-3, -18, 17)], head: CGPoint(x: 23, y: -42), tilt: 12, turn: 1.4,
        backLeg: Leg(line: [(-12, -15, 12), (-10, -8, 7)], foot: (-8, -3.8, 0)),
        frontLeg: Leg(line: [(8, -13, 9), (11, -8, 6)], foot: (15, -3.8, 0)),
        backArm: [(9, -25, 4.6), (18, -14, 4.4), (33, -8, 4)], frontArm: [(28, -26, 4.6), (44, -20, 4.4), (46.5, -8, 4)],
        acorn: (40, -11, 0))

    /// On the run, its paws at its sides.
    static let running = SquirrelPose(
        tail: [(-14, -14, 6), (-30, -14, 11), (-44, -24, 15), (-49, -41, 16), (-44, -58, 15), (-48, -71, 10.5), (-55, -72, 6.5), (-58, -66, 3.5)],
        body: [(12, -43, 10), (8, -34, 15), (2, -24, 17.5), (0, -21, 16.5)], head: CGPoint(x: 15, y: -55), tilt: 5, turn: 1.4,
        backLeg: Leg(line: [(-9, -16, 11), (-11, -9, 6.5)], foot: (-9, -4.5, 14)),
        frontLeg: Leg(line: [(9, -15, 9), (15, -9, 6)], foot: (20, -5, -12)),
        backArm: [(-2, -33, 4.6), (-7, -23, 4.4), (4, -21, 4)], frontArm: [(22, -32, 4.6), (31, -27, 4.4), (33, -36, 4)])

    /// A leap with both arms up.
    static let finish = SquirrelPose(
        tail: [(-8, -24, 6), (-24, -23, 10.5), (-39, -30, 14), (-46, -44, 14.5), (-45, -58, 12.5), (-50, -68, 8.5), (-57, -68, 5.5), (-60, -62, 3)],
        body: [(7, -46, 10), (6, -36, 15), (3, -26, 17), (2, -23, 16)], head: CGPoint(x: 8, y: -58), tilt: -5,
        backLeg: Leg(line: [(-7, -17, 10), (-12, -8, 6)], foot: (-14, -3, 24)),
        frontLeg: Leg(line: [(12, -17, 9), (20, -10, 6)], foot: (25, -7, -24)),
        backArm: [(-5, -36, 4.6), (-19, -41, 4.4), (-22, -56, 4)], frontArm: [(18, -36, 4.6), (34, -40, 4.4), (38, -56, 4)],
        joy: 1)

    /// Holding an acorn out to someone.
    static let giving = SquirrelPose(
        tail: carrying.tail, body: [(9, -42, 10), (7, -32, 15), (3, -20, 18.5), (2, -17, 17.5)], head: CGPoint(x: 11, y: -54), tilt: 3, turn: 1.6,
        backLeg: ready.backLeg, frontLeg: ready.frontLeg,
        backArm: [(-2, -32, 4.6), (8, -21, 4.4), (30, -23, 4)], frontArm: [(20, -33, 4.6), (32, -33, 4.4), (43, -25, 4)],
        acorn: (36.5, -29, 6))

    /// Reaching out for it.
    static let receiving = SquirrelPose(
        tail: carrying.tail, body: giving.body, head: CGPoint(x: 11, y: -54), tilt: -4, turn: 1.6,
        backLeg: ready.backLeg, frontLeg: ready.frontLeg,
        backArm: [(-2, -32, 4.6), (10, -20, 4.4), (30, -19, 4)], frontArm: [(20, -33, 4.6), (33, -35, 4.4), (43, -31, 4)],
        joy: 0.35)
}
