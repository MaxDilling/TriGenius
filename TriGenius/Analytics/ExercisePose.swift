import CoreGraphics
import Foundation
import simd

// MARK: - Exercise poses
//
// The keyframes behind an exercise's animation (`Assets/Exercises/exercise-poses.json`,
// keyed by `Exercise.id`; how to write one: `docs/exercise-poses.md`) and the one
// function that turns them into a 3D skeleton at a point in the rep. Metres, floor at
// y = 0, the figure faces +x, z points at the viewer: the near side is z > 0.
//
// In the JSON z always points outward from the body's middle, and one entry for
// hands, elbows, knees or feet stands for both sides.

nonisolated struct ExercisePose: Decodable, Sendable {
    typealias Point = SIMD3<Double>

    nonisolated enum Prop: String, Decodable, Sendable { 
        case barbell, dumbbell, dumbbells, goblet, kettlebell, trapBar = "trap_bar", abWheel = "ab_wheel"
        /// Turns once around the body from the first keyframe to the last, overhead at both.
        case jumpRope = "jump_rope"
    }
    nonisolated enum Grip: String, Decodable, Sendable {
        /// `neutral` turns with the forearm, square to it with the thumb up.
        case across, along, up, neutral

        func axis(_ forearm: Point) -> Point {
            switch self {
            case .across: [0, 0, 1]
            case .along: [1, 0, 0]
            case .up: [0, 1, 0]
            case .neutral: normalize(cross([0, 0, 1], forearm))
            }
        }
    }

    /// A level pad on legs; `x` is its centre, `top` the height of its surface.
    nonisolated struct Bench: Decodable, Sendable { var x, top, halfLength, halfWidth: Double }
    nonisolated struct PullupBar: Decodable, Sendable { var x, y: Double }
    nonisolated struct Tube: Decodable, Sendable {
        var from, to: Point
        var r: Double?
    }
    nonisolated struct Cable: Decodable, Sendable {
        /// What it pulls on: both hands, the near one, or a cuff on the near ankle.
        nonisolated enum Hand: String, Decodable, Sendable { case both, near, ankle }
        /// A straight bar, one strap handle that both hands close around, or a rope whose ends part.
        nonisolated enum Handle: String, Decodable, Sendable { case bar, strap, rope }
        var pulley: Point
        var hand: Hand
        var handle: Handle?
    }

    /// A padded block of a machine.
    nonisolated struct Pad: Decodable, Sendable {
        nonisolated enum Anchor: String, Decodable, Sendable {
            /// (front, along) from the pelvis, turning with the trunk.
            case torso
            /// (forward, up) from the ankle, turning with the foot.
            case feet
            /// (x, y) from the knee, level.
            case knees
            /// (x, y, outward) from one knee, level, sideways with it.
            case nearKnee = "near_knee", farKnee = "far_knee"
        }

        /// What the pad rides with; fixed in the world when nil.
        var on: Anchor?
        var center, half: Point
        var angle: Double?
    }

    nonisolated struct Hand: Decodable, Sendable {
        nonisolated enum Kind: String, CodingKey, CaseIterable {
            /// The middle of the fist in the world [x, y, z].
            case at
            /// Flat on a surface, fingers to +x [x, y, z].
            case palm
            /// Straight down below the shoulder [dx, z].
            case hang
            /// On a bar resting on the hips or the upper back [along, z]; its distance is solved.
            case hips, back
            /// Relative to the turned trunk [front, along, z].
            case trunk
            /// On the pull-up bar [z].
            case bar
        }

        var kind: Kind
        var v: Point

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Kind.self)
            guard let kind = c.allKeys.first else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown kind of hand"))
            }
            let v = try c.decode([Double].self, forKey: kind)
            self.kind = kind
            self.v = Point(v + Array(repeating: 0, count: 3 - min(v.count, 3)))
        }
    }

    nonisolated struct Foot: Decodable, Sendable {
        nonisolated enum Surface: String, Decodable, Sendable { case floor, bench }
        /// The ankle [x, y, z]; for a kneeling leg only its z counts.
        var ankle: Point
        /// Degrees, 0 flat, negative toes down.
        var pitch: Double?
        var toeOut: Double?
        /// The shin lies on this surface, toes to −x.
        var kneel: Surface?
    }

    nonisolated struct Keyframe: Decodable, Sendable {
        /// Exactly one of the two. `shoulders` without a y rests the upper back on the bench.
        var pelvis, shoulders: [Double]?
        /// Pelvis → shoulders and shoulders → head centre, degrees from +x.
        var torso, head: Double
        /// Degrees the shoulders turn against the pelvis, + toward the viewer.
        var twist: Double?
        /// Degrees the whole body turns around its spine, + toward the viewer: 90 lies on the far side.
        var roll: Double?
        /// Degrees the spine bends between the hips and the shoulders: to the side, + toward
        /// the near one, and rounded forward.
        var lean, curl: Double?
        /// Metres the shoulders are pulled up toward the ears.
        var shrug: Double?
        var hands: [Hand]
        var feet: [Foot]
    }

    /// The camera's turn around the figure in degrees: 0 from the side, + from behind.
    var yaw: Double
    /// Seconds: out to the last keyframe, hold, back to the first, hold.
    var tempo: SIMD4<Double>
    /// The side the elbows and knees bend to.
    var elbow, knee: [Point]
    var prop: Prop?
    var grip: Grip?
    /// Short machine handles in the fists.
    var handles: Bool?
    var bench: Bench?
    var pullupBar: PullupBar?
    var cable: Cable?
    /// An elastic loop around both ankles.
    var band: Bool?
    /// The floor end of a barbell whose other end is in the near hand.
    var landmine: Point?
    var pads: [Pad]?
    var tubes: [Tube]?
    /// What must touch through the whole rep; the pose check holds the pose to it.
    var contacts: [String]
    var keys: [Keyframe]

    /// Every keyframe has the same fields: blending pairs them up.
    fileprivate var isUniform: Bool {
        keys.count > 1 && !elbow.isEmpty && !knee.isEmpty && keys.allSatisfy { key in
            key.pelvis?.count == keys[0].pelvis?.count && key.shoulders?.count == keys[0].shoulders?.count
                && !key.hands.isEmpty && key.hands.map(\.kind) == keys[0].hands.map(\.kind)
                && !key.feet.isEmpty && key.feet.map(\.kneel) == keys[0].feet.map(\.kneel)
        }
    }

    // MARK: Time

    /// Where the rep stands `seconds` into the loop: 0 at the first keyframe, 1 at the
    /// last, eased in and out of each move.
    func progress(at seconds: Double) -> Double {
        let total = tempo.sum()
        var t = seconds.truncatingRemainder(dividingBy: total)
        if t < 0 { t += total }
        let ease = { (x: Double) in 0.5 - 0.5 * cos(.pi * x) }
        if t < tempo[0] { return ease(t / tempo[0]) }
        t -= tempo[0]
        if t < tempo[1] { return 1 }
        t -= tempo[1]
        if t < tempo[2] { return 1 - ease(t / tempo[2]) }
        return 0
    }

    /// The keyframes blended along a Catmull-Rom curve.
    static func blend(_ keys: [Keyframe], at progress: Double) -> Keyframe {
        let u = progress * Double(keys.count - 1)
        let i = min(max(Int(u), 0), max(keys.count - 2, 0)), t = u - Double(i)
        let near = [i - 1, i, i + 1, i + 2].map { keys[min(max($0, 0), keys.count - 1)] }
        let w = [-t + 2 * t * t - t * t * t, 2 - 5 * t * t + 3 * t * t * t, t + 4 * t * t - 3 * t * t * t, t * t * t - t * t].map { $0 / 2 }
        func mix(_ value: (Keyframe) -> Double) -> Double { zip(near, w).reduce(0) { $0 + value($1.0) * $1.1 } }
        func mix(_ value: (Keyframe) -> Point) -> Point { zip(near, w).reduce(.zero) { $0 + value($1.0) * $1.1 } }
        var key = near[1]
        key.pelvis = key.pelvis?.indices.map { n in mix { $0.pelvis?[n] ?? 0 } }
        key.shoulders = key.shoulders?.indices.map { n in mix { $0.shoulders?[n] ?? 0 } }
        key.torso = mix(\.torso)
        key.head = mix(\.head)
        key.twist = mix { $0.twist ?? 0 }
        key.roll = mix { $0.roll ?? 0 }
        key.lean = mix { $0.lean ?? 0 }
        key.curl = mix { $0.curl ?? 0 }
        key.shrug = mix { $0.shrug ?? 0 }
        for n in key.hands.indices { key.hands[n].v = mix { $0.hands[n].v } }
        for n in key.feet.indices {
            key.feet[n].ankle = mix { $0.feet[n].ankle }
            key.feet[n].pitch = mix { $0.feet[n].pitch ?? 0 }
            key.feet[n].toeOut = mix { $0.feet[n].toeOut ?? 0 }
        }
        return key
    }

    // MARK: Skeleton

    nonisolated enum Body {
        static let torso = 0.5, neck = 0.222, upperArm = 0.3, forearm = 0.33, thigh = 0.44, shin = 0.44
        /// Half the width of the shoulders and of the hips.
        static let shoulder = 0.172, hip = 0.1
    }

    /// The trunk's frame, enough to measure the distance to its surface.
    nonisolated struct Trunk: Sendable {
        var pelvis, up, front: Point
        /// Toward the near hip.
        var side: Point = [0, 0, 1]
        /// Radians the shoulders turn against the pelvis.
        var twist: Double
        /// How far the hips fold, 0 standing to 1 thighs square to the trunk: it flattens the buttocks.
        var flex = 0.0
        /// Metres the shoulders are pulled up.
        var shrug = 0.0
        /// Radians the spine bends over its length, evenly: forward and toward the near side.
        var bend = SIMD2<Double>.zero

        /// A point given as (front, along, side) on the straight trunk, in the world.
        func place(_ q: Point) -> Point {
            var q = q
            let a = length(bend)
            if a > 1e-6 {
                let b = bend / a, r = Body.torso / a, s = q.x * b.x + q.z * b.y, y = min(max(q.y, 0), Body.torso), t = y / r
                let shift = b * (r - (r - s) * cos(t) + (q.y - y) * sin(t) - s)
                q = [q.x + shift.x, (r - s) * sin(t) + (q.y - y) * cos(t), q.z + shift.y]
            }
            return pelvis + front * q.x + up * q.y + side * q.z
        }

        /// The inverse of `place`.
        private func straighten(_ p: Point) -> Point {
            let w = p - pelvis, q: Point = [dot(w, front), dot(w, up), dot(w, side)], a = length(bend)
            guard a > 1e-6, q.y > 0 else { return q }
            let b = bend / a, r = Body.torso / a, s = q.x * b.x + q.z * b.y, t = min(atan2(q.y, r - s), a)
            let ds = s - r * (1 - cos(t)), dy = q.y - r * sin(t), shift = b * (ds * cos(t) - dy * sin(t) - s)
            return [q.x + shift.x, r * t + ds * sin(t) + dy * cos(t), q.z + shift.y]
        }

        /// Signed distance from `p` to the trunk — `Figure::trunk` in `ExerciseFigure.metal`
        /// on the CPU, so contacts are solved against the surface that is drawn: change both together.
        func distance(_ p: Point) -> Double {
            let w = straighten(p), x = w.x, y = w.y, z = w.z, t = twist * min(1, max(0, y / Body.torso))
            let q: Point = [x * cos(t) + z * sin(t), y, z * cos(t) - x * sin(t)], f = flex
            var d = Self.ellipsoid(q - [0.005, 0.36, 0], [0.112, 0.18, 0.172])
            d = Self.join(d, Self.ellipsoid(q - [0.005, 0.17, 0], [0.086, 0.2, 0.126]), 0.08)
            d = Self.join(d, Self.ellipsoid(q - [0.006 + 0.008 * f, 0.015 + 0.014 * f, 0], [0.092 - 0.008 * f, 0.108 - 0.018 * f, 0.134]), 0.17)
            let buttock: Point = [q.x, q.y, (q.z * q.z + 0.0016).squareRoot()]
            d = Self.join(d, Self.ellipsoid(buttock - [-0.012 + 0.03 * f, 0.005 + 0.03 * f, 0.065], [0.074, 0.085, 0.078] * (1 - 0.12 * f)), 0.1)
            return Self.join(d, ExercisePose.cone([q.x, q.y, abs(q.z)], [-0.008, 0.53, 0], [-0.004, 0.478 + shrug, 0.16], 0.05, 0.056), 0.09)
        }

        /// Skips the points that a capsule around the whole trunk shows to be farther than one already measured.
        func distance(toNearestOf points: [Point]) -> Double {
            let shoulders = place([0, Body.torso, 0]), r = 0.24 + 0.1 * length(bend)
            return points.reduce(9) { best, p in
                ExercisePose.cone(p, pelvis, shoulders, r, r) < best ? min(best, distance(p)) : best
            }
        }

        private static func join(_ a: Double, _ b: Double, _ k: Double) -> Double {
            let h = max(k - abs(a - b), 0) / k
            return min(a, b) - h * h * k / 4
        }

        private static func ellipsoid(_ p: Point, _ r: Point) -> Double {
            let a = length(p / r), b = length(p / (r * r))
            return a < 1e-4 ? -r.min() : a * (a - 1) / b
        }
    }

    nonisolated struct Skeleton: Sendable {
        nonisolated struct Side: Sendable {
            var shoulder, elbow, hand, hip, knee, ankle: Point
            /// Out of each limb segment, square to it — the biceps, the elbow's side of the
            /// forearm, the quads, the shinbone: muscles are placed by it.
            var upperArmFront, forearmBack, thighFront, shinFront: Point
            /// The way the toes point, and out of the instep.
            var toes, instep: Point
            /// Along the handle in the fist, and out of the back of the hand.
            var grip, knuckles: Point
            var deltoidTop, deltoidEnd: Point
            var isPalm: Bool
            /// How far the hand and the foot fall short of where the pose wants them.
            var armMiss, legMiss: Double
        }

        nonisolated struct Block: Sendable {
            var center, half: Point
            /// Radians around z.
            var angle: Double
            var isMetal = false
        }

        nonisolated struct Rod: Sendable {
            var a, b: Point
            var r: Double
            /// Iron and rubber instead of steel.
            var isDark = false
        }

        var trunk: Trunk
        /// `chestUp`: along the spine at the shoulders.
        var shoulders, chestUp, head, headFront, headUp: Point
        /// Near side, far side.
        var sides: [Side]
        /// The centre of a barbell.
        var bar: Point?
        /// Dumbbells: centre and handle.
        var bells: [(center: Point, axis: Point)]
        /// The pose's own pads, then the bench.
        var blocks: [Block]
        var rods: [Rod]
        var cable: Rod?
    }

    func skeleton(at progress: Double) -> Skeleton {
        let k = Self.blend(keys, at: progress), twist = (k.twist ?? 0) * .pi / 180, roll = (k.roll ?? 0) * .pi / 180, across: Point = [0, 0, 1]
        let level = Self.direction(k.torso - 90)
        var trunk = Trunk(pelvis: .zero, up: Self.direction(k.torso), front: level * cos(roll) + across * sin(roll),
                          side: across * cos(roll) - level * sin(roll), twist: twist, shrug: k.shrug ?? 0,
                          bend: SIMD2(k.curl ?? 0, k.lean ?? 0) * .pi / 180)
        if let s = k.shoulders {
            let down = -trunk.place([0, Body.torso, 0])
            func pelvis(_ y: Double) -> Point { [s[0], y, 0] + down }
            if s.count > 1 {
                trunk.pelvis = pelvis(s[1])
            } else if let bench {
                let surface = bench.surface
                trunk.pelvis = pelvis(Self.settle(bench.top - 0.05, bench.top + 0.35) { y in
                    trunk.pelvis = pelvis(y)
                    return trunk.distance(toNearestOf: surface) + 0.005
                })
            }
        } else if let p = k.pelvis {
            trunk.pelvis = [p[0], p[1], p.count > 2 ? p[2] : 0]
        }
        let pelvis = trunk.pelvis, front = trunk.front, shoulders = trunk.place([0, Body.torso, 0])
        let up = trunk.place([0, Body.torso + 1, 0]) - shoulders
        let lateral = trunk.place([-sin(twist), Body.torso, cos(twist)]) - shoulders

        let legs = [1.0, -1].enumerated().map { i, s in leg(Self.entry(k.feet, i), hint: Self.entry(knee, i), side: s, trunk: trunk, roll: roll) }
        trunk.flex = legs.map { min(1, max(0, dot(normalize($0.limb.joint - $0.hip), front))) }.reduce(0, +) / 2
        let lean = simd_quatd(angle: (k.lean ?? 0) * .pi / 180, axis: front)

        let solid = trunk
        /// Pushes a bar at `along` the spine out from it until it rests on the body.
        func rest(_ along: Double, _ way: Double, zs: [Double], upTo: Double, thighs: Bool) -> Point {
            func at(_ f: Double) -> Point { solid.place([way * f, along, 0]) }
            return at(Self.settle(0.02, upTo) { f in
                zs.map { z in
                    let u: Point = [at(f).x, at(f).y, z]
                    return ([solid.distance(u)] + (thighs ? legs.map { Self.cone(u, $0.hip, $0.limb.joint, 0.074, 0.066) } : [])).min() ?? 0
                }.min()! - 0.014
            })
        }

        let sides = [1.0, -1].enumerated().map { i, s -> Skeleton.Side in
            let hand = Self.entry(k.hands, i), v = hand.v, shoulder = shoulders + lateral * (s * Body.shoulder) + up * trunk.shrug
            let target: Point
            switch hand.kind {
            case .at, .palm: target = [v.x, v.y, v.z * s]
            case .hang: target = [shoulder.x + v.x, shoulder.y - 0.622, pelvis.z + v.y * s]
            case .hips:
                let p = rest(v.x, 1, zs: [0, 0.04, 0.08, 0.12, 0.15], upTo: 0.4, thighs: true)
                target = [p.x, p.y, v.y * s]
            case .back:
                let p = rest(v.x, -1, zs: [0, 0.05, 0.1, 0.15], upTo: 0.3, thighs: false)
                target = [p.x, p.y, v.y * s]
            case .trunk: target = trunk.place([v.x * cos(twist) - v.z * s * sin(twist), v.y, v.x * sin(twist) + v.z * s * cos(twist)])
            case .bar: target = [pullupBar?.x ?? 0, pullupBar?.y ?? 0, v.x * s]
            }
            let isPalm = hand.kind == .palm
            let arm = Self.twoBone(root: shoulder, target: target, Body.upperArm, Body.forearm, hint: Self.entry(elbow, i) * [1, 1, s])
            let upper = normalize(arm.joint - shoulder), lower = arm.end - arm.joint
            let grip = isPalm ? .across : self.grip ?? (prop == .barbell || pullupBar != nil || cable != nil ? .across : .along)
            let axis = (i == 0 ? landmine : nil).map { normalize(target - $0) } ?? (grip == .across ? [0, 0, -s] : grip.axis(lower))
            // From the roof of the shoulder, which stays with the trunk, to the outside of
            // the upper arm: placed by the arm alone it slides under the armpit overhead.
            let roof = normalize(lateral * s + up * 1.2)
            let leg = legs[i]
            return Skeleton.Side(
                shoulder: shoulder, elbow: arm.joint, hand: arm.end, hip: leg.hip, knee: leg.limb.joint, ankle: leg.limb.end,
                upperArmFront: -Self.bendSide(arm.bend, along: upper), forearmBack: Self.square(arm.bend, to: lower),
                thighFront: Self.square(leg.limb.bend, to: leg.limb.joint - leg.hip), shinFront: Self.square(leg.limb.bend, to: leg.limb.end - leg.limb.joint),
                toes: leg.toes, instep: leg.instep, grip: axis, knuckles: isPalm ? [1, 0, 0] : Self.square(lower, to: axis),
                deltoidTop: shoulder + roof * 0.06, deltoidEnd: shoulder + upper * 0.14 + (roof - upper * dot(roof, upper)) * 0.055,
                isPalm: isPalm, armMiss: arm.miss, legMiss: leg.limb.miss)
        }

        let face = Self.direction(k.head - 90), headUp = lean.act(Self.direction(k.head))
        var skeleton = Skeleton(
            trunk: trunk, shoulders: shoulders, chestUp: up, head: shoulders + headUp * Body.neck,
            headFront: lean.act(face * cos(roll + twist) + across * sin(roll + twist)), headUp: headUp, sides: sides,
            bar: prop == .barbell ? [(sides[0].hand.x + sides[1].hand.x) / 2, (sides[0].hand.y + sides[1].hand.y) / 2, 0] : nil,
            bells: [], blocks: [], rods: (tubes ?? []).map { .init(a: $0.from, b: $0.to, r: $0.r ?? 0.022) })
        addProp(to: &skeleton, at: progress)
        skeleton.blocks = (pads ?? []).map { block($0, on: skeleton, key: k) } + (bench?.blocks ?? [])
        addRods(to: &skeleton)
        return skeleton
    }

    /// What the hands hold, except a barbell: the skeleton carries it as `bar`.
    private func addProp(to s: inout Skeleton, at progress: Double) {
        switch prop {
        case .goblet: s.bells = [((s.sides[0].hand + s.sides[1].hand) / 2, s.chestUp)]
        case .dumbbell: s.bells = [(s.sides[0].hand, s.sides[0].grip)]
        case .dumbbells: s.bells = s.sides.map { ($0.hand, $0.grip) }
        case .kettlebell:
            let hands = (s.sides[0].hand + s.sides[1].hand) / 2, down = normalize(hands - (s.sides[0].elbow + s.sides[1].elbow) / 2)
            let ball = hands + down * 0.17, wide: Point = [0, 0, 0.075]
            s.rods += [.init(a: hands - wide, b: hands + wide, r: 0.015, isDark: true), .init(a: ball, b: ball + down * 0.01, r: 0.09, isDark: true)]
                + [wide, -wide].map { .init(a: hands + $0, b: ball + $0 * 0.8, r: 0.015, isDark: true) }
        case .trapBar:
            // A hexagon around the legs, its corners on the sleeves, the handles across it.
            let middle = (s.sides[0].hand + s.sides[1].hand) / 2, z = abs(s.sides[0].hand.z - middle.z)
            func rod(_ a: Point, _ b: Point, _ r: Double = 0.016) { s.rods.append(.init(a: middle + a, b: middle + b, r: r)) }
            for side in [1.0, -1] {
                rod([0.32 * side, 0, -0.2], [0.32 * side, 0, 0.2])
                for x in [0.32, -0.32] { rod([x, 0, 0.2 * side], [0, 0, 0.48 * side]) }
                rod([-0.32 * (0.48 - z) / 0.28, 0, z * side], [0.32 * (0.48 - z) / 0.28, 0, z * side])
                rod([0, 0, 0.48 * side], [0, 0, 0.9 * side], 0.025)
            }
        case .abWheel:
            // The tyre as a ring of rods, the axle through both fists.
            let hub = (s.sides[0].hand + s.sides[1].hand) / 2, axle: Point = [0, 0, abs(s.sides[0].hand.z - hub.z) + 0.05]
            s.rods.append(.init(a: hub - axle, b: hub + axle, r: 0.015))
            s.rods += (0..<10).map { .init(a: hub + Self.direction(Double($0) * 36) * 0.07, b: hub + Self.direction(Double($0 + 1) * 36) * 0.07, r: 0.02, isDark: true) }
        case .jumpRope:
            // A wide loop from fist to fist, long enough to brush the floor.
            let hands = (s.sides[0].hand + s.sides[1].hand) / 2, half = abs(s.sides[0].hand.z - hands.z)
            let out = Self.direction(90 - 360 * progress) * (hands.y - 0.01)
            let loop = (0...14).map { n -> Point in
                let a = Double(n) / 14 * .pi, z = cos(a)
                return hands + out * pow(max(0, sin(a)), 0.6) + [0, 0, half * copysign(pow(abs(z), 0.6), z)]
            }
            s.rods += zip(loop, loop.dropFirst()).map { .init(a: $0, b: $1, r: 0.008, isDark: true) }
        case .barbell, nil: break
        }
    }

    /// A pad where its anchor has carried it.
    private func block(_ pad: Pad, on s: Skeleton, key k: Keyframe) -> Skeleton.Block {
        let turn = (pad.angle ?? 0) * .pi / 180, foot = Self.entry(k.feet, 0).pitch ?? 0
        let (origin, tilt): (Point, Double) = switch pad.on {
        case .torso: (s.trunk.pelvis, k.torso - 90)
        case .feet: (s.sides[0].ankle, foot)
        case .knees, .nearKnee: (s.sides[0].knee, 0)
        case .farKnee: (s.sides[1].knee, 0)
        case nil: (.zero, 0)
        }
        let c = Self.direction(tilt) * pad.center.x + Self.direction(tilt + 90) * pad.center.y
        let z = pad.on == .nearKnee ? origin.z + pad.center.z : pad.on == .farKnee ? origin.z - pad.center.z : pad.center.z
        if pad.on == .torso { // turned by the spine's bend up to its height
            return .init(center: s.trunk.place([pad.center.x, pad.center.y, 0]) + [0, 0, z], half: pad.half,
                         angle: turn + tilt * .pi / 180 - s.trunk.bend.x * min(1, max(0, pad.center.y / Body.torso)))
        }
        return .init(center: [origin.x + c.x, origin.y + c.y, z], half: pad.half, angle: turn + tilt * .pi / 180)
    }

    private func addRods(to s: inout Skeleton) {
        if let b = pullupBar {
            s.rods.append(.init(a: [b.x, b.y, -0.62], b: [b.x, b.y, 0.62], r: 0.016))
            s.rods += [0.62, -0.62].map { .init(a: [b.x, 0, $0], b: [b.x, b.y, $0], r: 0.024) }
        }
        if handles == true { s.rods += s.sides.map { .init(a: $0.hand - $0.grip * 0.075, b: $0.hand + $0.grip * 0.075, r: 0.015) } }
        if band == true { s.rods.append(.init(a: s.sides[0].ankle, b: s.sides[1].ankle, r: 0.012, isDark: true)) }
        if let landmine {
            let hand = s.sides[0].hand
            s.rods.append(.init(a: landmine, b: hand + normalize(hand - landmine) * 0.08, r: 0.02))
        }
        if let cable {
            let near = s.sides[0], span = near.hand - s.sides[1].hand, q = cable.pulley, kind = cable.handle ?? .bar
            var end = cable.hand == .ankle ? mix(near.ankle, near.knee, t: 0.1) : cable.hand == .near ? near.hand : near.hand - span / 2
            let handle = cable.hand == .ankle ? normalize(near.knee - near.ankle) * 0.02
                : cable.hand == .near ? near.grip * 0.07 : normalize(span) * (length(span) / 2 + 0.06)
            switch kind {
            case .bar:
                s.rods.append(.init(a: end - handle, b: end + handle, r: cable.hand == .ankle ? 0.05 : 0.015, isDark: cable.hand == .ankle))
            case .strap:
                let grip = near.grip * 0.055, tip = end + normalize(q - end) * 0.13
                s.rods += [.init(a: end - grip, b: end + grip, r: 0.015), .init(a: tip, b: end - grip, r: 0.007, isDark: true), .init(a: tip, b: end + grip, r: 0.007, isDark: true)]
                end = tip
            case .rope:
                let tip = end + normalize(q - end) * 0.14
                s.rods += s.sides.map { .init(a: tip, b: $0.hand + normalize($0.hand - tip) * 0.07, r: 0.013, isDark: true) }
                end = tip
            }
            let rope = Skeleton.Rod(a: q, b: end, r: 0.005)
            s.cable = rope
            s.rods += [rope, .init(a: [q.x, 0, q.z], b: [q.x, q.y + 0.06, q.z], r: 0.026),
                       .init(a: q - [0, 0, 0.02], b: q + [0, 0, 0.02], r: 0.045)]
        }
    }

    private typealias Leg = (hip: Point, limb: Limb, toes: Point, instep: Point)

    private func leg(_ foot: Foot, hint: Point, side s: Double, trunk: Trunk, roll: Double) -> Leg {
        let hip = trunk.pelvis + trunk.side * (s * Body.hip), target = foot.ankle * [1, 1, s]
        var limb = Self.twoBone(root: hip, target: target, Body.thigh, Body.shin, hint: hint * [1, 1, s]), pitch = foot.pitch ?? 0
        if let surface = foot.kneel {
            let top = surface == .bench ? bench?.top ?? 0 : 0, dy = top + 0.052 - hip.y, dz = target.z - hip.z
            let knee: Point = [hip.x + max(0, Body.thigh * Body.thigh - dy * dy - dz * dz).squareRoot(), top + 0.052, target.z]
            let ankle: Point = [knee.x - Body.shin + 0.001, top + 0.047, target.z]
            limb = (knee, ankle, Self.square(knee - (hip + ankle) / 2, to: ankle - hip), max(0, hypot(dy, dz) - Body.thigh))
            pitch = 186
        }
        let out = (foot.toeOut ?? 0) * .pi / 180, g = Self.direction(pitch)
        let turn = simd_quatd(angle: -roll, axis: trunk.up)
        return (hip, limb, turn.act(normalize([g.x * cos(out), g.y, s * sin(out) * abs(g.x)])), turn.act(Self.direction(pitch + 90)))
    }

    // MARK: Geometry

    typealias Limb = (joint: Point, end: Point, bend: Point, miss: Double)

    /// Two-bone IK: a limb of segments `a` and `b` from `root` toward `target`, its joint
    /// on the `hint` side. A target out of reach leaves the limb straight.
    static func twoBone(root: Point, target: Point, _ a: Double, _ b: Double, hint: Point) -> Limb {
        let d = target - root, l = length(d), x = d / max(l, 1e-9)
        let r = min(max(l, abs(a - b) + 1e-4), a + b - 1e-4), c = (a * a + r * r - b * b) / (2 * a * r)
        let n = normalize(hint - x * dot(hint, x))
        return (root + x * (a * c) + n * (a * max(0, 1 - c * c).squareRoot()), root + x * r, n, l - r)
    }

    static func direction(_ degrees: Double) -> Point { [cos(degrees * .pi / 180), sin(degrees * .pi / 180), 0] }

    /// Distance from `p` to a segment thickened from `r1` at `a` to `r2` at `b`.
    static func cone(_ p: Point, _ a: Point, _ b: Point, _ r1: Double, _ r2: Double) -> Double {
        let d = b - a, h = min(1, max(0, dot(p - a, d) / max(dot(d, d), 1e-12)))
        return length(p - a - d * h) - r1 - (r2 - r1) * h
    }

    /// One entry stands for both sides.
    private static func entry<T>(_ entries: [T], _ side: Int) -> T { entries[min(side, entries.count - 1)] }

    private static func square(_ v: Point, to axis: Point) -> Point {
        let a = normalize(axis)
        return normalize(v - a * dot(v, a))
    }

    /// The bend side of a limb's first bone, square to it. Projecting `bend` alone flips
    /// once the limb folds past a right angle.
    private static func bendSide(_ bend: Point, along bone: Point) -> Point {
        let s = dot(bone, bend), rest = bone - bend * s, c = length(rest)
        return normalize(bend * c - rest * (s / max(c, 1e-6)))
    }

    /// The value in the range at which the growing `f` reaches 0, by regula falsi
    /// (Illinois): `f` measures the whole body, so every call saved counts.
    private static func settle(_ low: Double, _ high: Double, _ f: (Double) -> Double) -> Double {
        var lo = low, hi = high, fLo = f(low), fHi = f(high), last = 0.0
        if fLo >= 0 { return low }
        if fHi <= 0 { return high }
        for _ in 0..<30 {
            let x = (lo * fHi - hi * fLo) / (fHi - fLo), y = f(x)
            if abs(y) < 1e-6 || hi - lo < 1e-7 { return x }
            if y > 0 {
                (hi, fHi) = (x, y)
                if last > 0 { fLo /= 2 }
            } else {
                (lo, fLo) = (x, y)
                if last < 0 { fHi /= 2 }
            }
            last = y
        }
        return (lo + hi) / 2
    }
}

extension ExercisePose.Bench {
    nonisolated static let thickness = 0.09

    /// Points over the surface and down both ends.
    nonisolated var surface: [SIMD3<Double>] {
        (0...8).flatMap { i in
            (0...8).flatMap { j -> [SIMD3<Double>] in
                let z = halfWidth * (Double(j) / 4 - 1), y = top - Self.thickness * Double(i) / 8
                return [[x + halfLength * (Double(i) / 4 - 1), top, z], [x + halfLength, y, z], [x - halfLength, y, z]]
            }
        }
    }

    /// The pad, two legs and their feet.
    nonisolated var blocks: [ExercisePose.Skeleton.Block] {
        let leg = (top - Self.thickness) / 2
        return [.init(center: [x, top - Self.thickness / 2, 0], half: [halfLength, Self.thickness / 2, halfWidth], angle: 0)]
            + [halfWidth * 0.72, -halfWidth * 0.72].flatMap { z -> [ExercisePose.Skeleton.Block] in
                [.init(center: [x, leg, z], half: [0.022, leg, 0.022], angle: 0, isMetal: true),
                 .init(center: [x, 0.024, z], half: [halfLength + 0.02, 0.022, 0.022], angle: 0, isMetal: true)]
            }
    }
}

nonisolated enum ExercisePoses {
    /// Loaded on first use — only screens that draw an exercise need the keyframes.
    static let all: [String: ExercisePose] = {
        guard let url = Bundle.main.url(forResource: "exercise-poses", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return ((try? decoder.decode([String: ExercisePose].self, from: data)) ?? [:]).filter { $0.value.isUniform }
    }()

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
