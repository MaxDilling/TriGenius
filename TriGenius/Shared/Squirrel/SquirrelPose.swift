import Foundation

// MARK: - The squirrel's poses
//
// Lines of knots a `Squirrel` is drawn along: x, y and half the thickness there, facing right,
// the ground at y 200. Two poses with as many knots in each line can be blended.

nonisolated struct SquirrelPose {
    typealias Knot = (x: Double, y: Double, r: Double)

    /// A leg down to its heel, and the foot from heel to toes.
    struct Leg {
        var leg: [Knot]
        var foot: [Knot]
    }

    /// An arm from shoulder to wrist, and where the fingers point, in degrees.
    struct Arm {
        var line: [Knot]
        var fingers: Double
    }

    /// From the rump to the tip.
    var tail: [Knot]
    /// From the neck to the seat.
    var torso: [Knot]
    var neck: CGPoint
    /// The nose up or down, in degrees.
    var tilt: Double
    var nearLeg: Leg, farLeg: Leg
    var nearArm: Arm, farArm: Arm
    var acorn: (x: Double, y: Double, angle: Double)?
    var ears = -14.0
    /// 0 is a wide open eye, 1 a closed one.
    var lid = 0.35
    /// How much lower the lid is at the nose than at the back: up is stern, down is at ease.
    var brow = 1.0
    /// How far the corner of the mouth is up.
    var smile = 1.0

    /// This pose on its way to another.
    func blended(to other: SquirrelPose, by t: Double) -> SquirrelPose {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        func mix(_ a: [Knot], _ b: [Knot]) -> [Knot] { zip(a, b).map { (mix($0.x, $1.x), mix($0.y, $1.y), mix($0.r, $1.r)) } }
        func mix(_ a: Leg, _ b: Leg) -> Leg { Leg(leg: mix(a.leg, b.leg), foot: mix(a.foot, b.foot)) }
        func mix(_ a: Arm, _ b: Arm) -> Arm { Arm(line: mix(a.line, b.line), fingers: mix(a.fingers, b.fingers)) }
        var held = acorn
        if let a = acorn, let b = other.acorn { held = (mix(a.x, b.x), mix(a.y, b.y), mix(a.angle, b.angle)) }
        return SquirrelPose(tail: mix(tail, other.tail), torso: mix(torso, other.torso),
                            neck: CGPoint(x: mix(neck.x, other.neck.x), y: mix(neck.y, other.neck.y)), tilt: mix(tilt, other.tilt),
                            nearLeg: mix(nearLeg, other.nearLeg), farLeg: mix(farLeg, other.farLeg),
                            nearArm: mix(nearArm, other.nearArm), farArm: mix(farArm, other.farArm),
                            acorn: held, ears: mix(ears, other.ears), lid: mix(lid, other.lid),
                            brow: mix(brow, other.brow), smile: mix(smile, other.smile))
    }
}

nonisolated extension SquirrelPose {
    /// On its marks: both hands on the line.
    static let ready = SquirrelPose(
        tail: [(66, 140, 8), (45, 129, 15), (30, 108, 22), (28, 84, 25), (34, 58, 26), (46, 36, 22), (36, 14, 13), (10, 18, 0.6)],
        torso: [(158, 104, 14), (138, 112, 23), (106, 124, 28), (82, 142, 25)], neck: CGPoint(x: 160, y: 98), tilt: 0,
        nearLeg: Leg(leg: [(84, 142, 26), (112, 156, 19), (118, 174, 10), (98, 188, 6.5)], foot: [(96, 193, 6.5), (116, 193, 7), (138, 195.5, 4.5)]),
        farLeg: Leg(leg: [(76, 146, 20), (62, 166, 11), (40, 180, 6)], foot: [(30, 180, 6), (42, 190, 6.5), (56, 195.5, 4.5)]),
        nearArm: Arm(line: [(142, 116, 11), (138, 142, 9), (152, 164, 6.5), (164, 184, 5)], fingers: 52),
        farArm: Arm(line: [(152, 118, 9), (157, 142, 7.5), (168, 162, 6), (182, 184, 5)], fingers: 50),
        lid: 0.3, smile: 0.2)

    /// Sitting tall, the week's acorn in its hands.
    static let proud = SquirrelPose(
        tail: [(108, 192, 8), (76, 190, 15), (50, 168, 24), (46, 130, 27), (54, 92, 26), (50, 58, 22), (26, 43, 13), (4, 58, 0.6)],
        torso: [(142, 74, 14), (137, 98, 23), (127, 132, 30), (120, 168, 30)], neck: CGPoint(x: 141, y: 70), tilt: -9,
        nearLeg: Leg(leg: [(112, 162, 28), (136, 156, 24), (142, 172, 14), (118, 188, 8)], foot: [(112, 193, 7), (140, 192, 7.5), (168, 195, 5)]),
        farLeg: Leg(leg: [(130, 170, 20), (146, 176, 10)], foot: [(140, 192, 7), (160, 192, 7), (184, 195.5, 4.5)]),
        nearArm: Arm(line: [(133, 98, 11), (127, 120, 9.5), (144, 133, 7), (166, 125, 5)], fingers: -28),
        farArm: Arm(line: [(150, 100, 8), (164, 118, 6.5), (174, 116, 5)], fingers: -50),
        acorn: (182, 104, 14), lid: 0.42, brow: -2, smile: 1)

    /// Flat on its belly, as squirrels lie when they are done.
    static let resting = SquirrelPose(
        tail: [(56, 184, 10), (30, 178, 17), (14, 156, 21), (26, 132, 22), (56, 130, 21), (86, 140, 15), (112, 152, 0.6)],
        torso: [(158, 178, 14), (134, 176, 21), (98, 174, 26), (62, 180, 20)], neck: CGPoint(x: 160, y: 184), tilt: 4,
        nearLeg: Leg(leg: [(72, 182, 18), (52, 186, 13), (34, 190, 8)], foot: [(34, 193, 6.5), (16, 194, 7), (-6, 196, 4.5)]),
        farLeg: Leg(leg: [(70, 184, 10), (60, 188, 8)], foot: [(60, 192, 5), (50, 193, 5)]),
        nearArm: Arm(line: [(140, 186, 11), (160, 193, 7), (182, 195.5, 4.5)], fingers: 4),
        farArm: Arm(line: [(150, 190, 6), (170, 194, 5)], fingers: 0),
        ears: -38, lid: 1, smile: 0.6)

    /// Leaning back against its tail, a hand on the knee.
    static let waiting = SquirrelPose(
        tail: [(80, 190, 8), (54, 184, 17), (38, 158, 24), (44, 120, 26), (58, 84, 23), (48, 54, 17), (26, 42, 12), (4, 58, 0.6)],
        torso: [(118, 84, 14), (110, 106, 23), (100, 140, 29), (98, 170, 29)], neck: CGPoint(x: 119, y: 82), tilt: 8,
        nearLeg: Leg(leg: [(98, 172, 27), (128, 150, 18), (146, 158, 11), (150, 184, 6.5)], foot: [(148, 193, 6.5), (166, 192, 7), (190, 195.5, 4.5)]),
        farLeg: Leg(leg: [(110, 178, 18), (150, 186, 9), (176, 190, 7)], foot: [(180, 192, 7), (194, 180, 6.5), (200, 164, 4.5)]),
        nearArm: Arm(line: [(110, 108, 11), (106, 132, 9), (124, 140, 7), (143, 138, 5)], fingers: 40),
        farArm: Arm(line: [(122, 108, 8), (142, 126, 6), (152, 138, 5)], fingers: 60),
        lid: 0.55, brow: -2.6, smile: -0.3)

    /// Bringing an acorn, on two feet.
    static let carrying = SquirrelPose(
        tail: [(92, 176, 8), (66, 176, 15), (40, 158, 23), (30, 122, 26), (38, 84, 25), (34, 52, 21), (14, 38, 12), (-8, 54, 0.6)],
        torso: [(156, 72, 14), (147, 96, 22), (130, 124, 27), (112, 150, 26)], neck: CGPoint(x: 156, y: 69), tilt: 2,
        nearLeg: Leg(leg: [(112, 148, 25), (134, 159, 16), (134, 176, 10), (124, 188, 6.5)], foot: [(122, 192, 6.5), (142, 192, 7), (166, 195.5, 4.5)]),
        farLeg: Leg(leg: [(108, 152, 20), (100, 172, 10), (82, 182, 7)], foot: [(76, 178, 6), (86, 190, 6.5), (100, 195.5, 4.5)]),
        nearArm: Arm(line: [(144, 98, 11), (142, 122, 9), (160, 132, 7), (182, 124, 5)], fingers: -24),
        farArm: Arm(line: [(160, 100, 8), (176, 118, 6.5), (188, 116, 5)], fingers: -50),
        acorn: (198, 104, 12), lid: 0.35, brow: 0, smile: 0.4)

    /// Setting it down in front of itself.
    static let placing = SquirrelPose(
        tail: [(80, 164, 8), (56, 152, 15), (36, 122, 23), (38, 84, 26), (50, 52, 23), (46, 26, 16), (26, 14, 11), (4, 30, 0.6)],
        torso: [(158, 124, 14), (140, 128, 23), (112, 136, 28), (90, 156, 26)], neck: CGPoint(x: 160, y: 121), tilt: 16,
        nearLeg: Leg(leg: [(92, 156, 26), (118, 162, 19), (120, 178, 11), (106, 189, 6.5)], foot: [(104, 193, 6.5), (124, 193, 7), (148, 195.5, 4.5)]),
        farLeg: Leg(leg: [(84, 160, 20), (72, 176, 10), (58, 184, 7)], foot: [(52, 184, 6), (62, 192, 6.5), (76, 195.5, 4.5)]),
        nearArm: Arm(line: [(140, 134, 11), (142, 156, 9), (164, 166, 6.5), (190, 168, 5)], fingers: -6),
        farArm: Arm(line: [(152, 136, 8), (176, 152, 6), (196, 156, 5)], fingers: -20),
        acorn: (208, 178, 4), lid: 0.45, smile: 0.8)

    /// A leap with the arms up.
    static let finish = SquirrelPose(
        tail: [(92, 146, 8), (68, 152, 14), (40, 146, 20), (18, 122, 23), (14, 90, 21), (2, 64, 16), (-18, 56, 10), (-38, 72, 0.6)],
        torso: [(146, 66, 14), (144, 90, 23), (130, 118, 26), (112, 142, 24)], neck: CGPoint(x: 146, y: 62), tilt: -14,
        nearLeg: Leg(leg: [(112, 140, 24), (144, 146, 17), (166, 160, 9), (164, 180, 6)], foot: [(162, 190, 6), (178, 186, 6.5), (200, 178, 4.5)]),
        farLeg: Leg(leg: [(108, 144, 19), (86, 164, 11), (62, 166, 7)], foot: [(54, 166, 6), (42, 178, 6.5), (34, 194, 4.5)]),
        nearArm: Arm(line: [(140, 88, 11), (122, 74, 9), (104, 54, 7), (98, 30, 5)], fingers: -84),
        farArm: Arm(line: [(156, 86, 8), (180, 74, 7), (196, 54, 5.5), (204, 34, 4.5)], fingers: -70),
        lid: 0.55, brow: -2, smile: 1.4)

    /// Holding an acorn out to someone.
    static let giving = SquirrelPose(
        tail: [(94, 184, 8), (66, 184, 15), (40, 164, 23), (32, 126, 26), (42, 88, 25), (40, 56, 20), (20, 40, 12), (-2, 56, 0.6)],
        torso: [(146, 72, 14), (139, 96, 23), (126, 128, 29), (114, 160, 27)], neck: CGPoint(x: 146, y: 68), tilt: -4,
        nearLeg: Leg(leg: [(110, 156, 26), (134, 158, 20), (134, 176, 11), (112, 189, 7)], foot: [(108, 193, 7), (134, 192, 7.5), (160, 195, 5)]),
        farLeg: Leg(leg: [(124, 166, 18), (138, 178, 9)], foot: [(134, 192, 6.5), (152, 192, 7), (174, 195.5, 4.5)]),
        nearArm: Arm(line: [(136, 96, 11), (140, 120, 9), (164, 122, 7), (190, 110, 5)], fingers: -10),
        farArm: Arm(line: [(150, 100, 7), (158, 122, 6), (144, 138, 5)], fingers: 160),
        acorn: (208, 96, 8), lid: 0.4, brow: -2, smile: 1)

    /// Reaching out for it.
    static let receiving = SquirrelPose(
        tail: [(84, 158, 8), (58, 160, 15), (32, 142, 22), (22, 108, 25), (34, 72, 23), (52, 46, 18), (50, 22, 11), (28, 14, 0.6)],
        torso: [(156, 92, 14), (142, 108, 23), (118, 130, 27), (98, 152, 25)], neck: CGPoint(x: 157, y: 88), tilt: -6,
        nearLeg: Leg(leg: [(100, 150, 25), (126, 160, 18), (125, 178, 11), (108, 189, 6.5)], foot: [(106, 193, 6.5), (126, 193, 7), (150, 195.5, 4.5)]),
        farLeg: Leg(leg: [(92, 156, 20), (74, 172, 10), (56, 180, 7)], foot: [(48, 180, 6), (58, 190, 6.5), (72, 195.5, 4.5)]),
        nearArm: Arm(line: [(142, 112, 11), (146, 134, 9), (168, 136, 6.5), (190, 122, 5)], fingers: -20),
        farArm: Arm(line: [(154, 112, 8), (174, 116, 6.5), (194, 100, 5)], fingers: -30),
        lid: 0.2, brow: -1.6, smile: 0.6)
}
