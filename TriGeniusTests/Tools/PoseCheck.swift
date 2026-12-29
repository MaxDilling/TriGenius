import Foundation
import simd
@testable import TriGenius

// Holds a pose to what a body can do: nothing passes through anything else, contacts
// hold, hands and feet reach their targets, joints stay in range and no part jumps.
// It proves geometry, not good form. Runs over every bundled pose in `ExercisePoseTests`.

struct PoseCheck {
    private typealias Point = ExercisePose.Point
    private typealias Capsule = (a: Point, b: Point, r: Double)

    let pose: ExercisePose
    /// The worst case per message: how far past its limit, and where in the rep.
    private var found: [String: (excess: Double, unit: String, at: Int)] = [:]
    private static let steps = 60

    /// One line per problem, empty for a sound pose.
    static func problems(of pose: ExercisePose) -> [String] {
        var check = PoseCheck(pose: pose)
        check.run()
        return check.found.sorted { $0.key < $1.key }.map { String(format: "%@: %.1f %@ at %d %%", $0.key, $0.value.excess, $0.value.unit, $0.value.at) }
    }

    /// Degrees each elbow and knee is bent at every keyframe, 0 straight.
    static func bends(of pose: ExercisePose) -> String {
        let keys = pose.keys.indices.map { pose.skeleton(at: Double($0) / Double(pose.keys.count - 1)) }
        return zip(["near", "far"], 0...1).map { name, i in
            let sides = keys.map { $0.sides[i] }
            let elbows = sides.map { Int(degrees($0.elbow - $0.shoulder, $0.hand - $0.elbow)) }, knees = sides.map { Int(degrees($0.knee - $0.hip, $0.ankle - $0.knee)) }
            return "\(name) elbow \(elbows) knee \(knees)"
        }.joined(separator: ", ")
    }

    private init(pose: ExercisePose) { self.pose = pose }

    private mutating func hit(_ message: String, _ excess: Double, _ unit: String, _ step: Int) {
        if excess > found[message]?.excess ?? 0 { found[message] = (excess, unit, step * 100 / Self.steps) }
    }

    /// `gap` in metres may not fall below `limit`.
    private mutating func keep(_ message: String, _ gap: Double, above limit: Double, _ step: Int) {
        if gap < limit { hit(message, -gap * 100, "cm", step) }
    }

    private mutating func run() {
        let rep = (0...Self.steps).map { pose.skeleton(at: Double($0) / Double(Self.steps)) }
        for (step, s) in rep.enumerated() {
            collisions(s, step)
            contacts(s, step)
            limits(s, step)
            if step > 0 { continuity(rep[step - 1], s, step) }
        }
    }

    // MARK: Collisions

    private static let names = ["near", "far"]

    private func parts(_ s: ExercisePose.Skeleton) -> [String: Capsule] {
        var parts: [String: Capsule] = ["head": (s.head, s.head, 0.1)]
        for (name, i) in zip(Self.names, s.sides) {
            parts["\(name) upper arm"] = (mix(i.shoulder, i.elbow, t: 0.4), i.elbow, 0.04)
            parts["\(name) forearm"] = (i.elbow, i.hand, 0.034)
            parts["\(name) thigh"] = (mix(i.hip, i.knee, t: 0.25), i.knee, 0.066)
            parts["\(name) shin"] = (i.knee, i.ankle, 0.043)
        }
        if let bar = s.bar { parts["barbell"] = (bar - [0, 0, 1], bar + [0, 0, 1], 0.014) }
        for (name, bell) in zip(Self.names, s.bells) {
            parts["\(pose.prop == .goblet ? "held" : name) dumbbell"] = (bell.center - bell.axis * 0.1, bell.center + bell.axis * 0.1, 0.066)
        }
        return parts
    }

    /// Parts that touch by design: neighbours in a limb, a fist and what it holds.
    private func belong(_ a: String, _ b: String) -> Bool {
        let pair = [a, b], sameSide = a.split(separator: " ")[0] == b.split(separator: " ")[0]
        let isHeld = pair.contains { $0.hasSuffix("dumbbell") }, hasForearm = pair.contains { $0.hasSuffix("forearm") }
        if isHeld { return hasForearm && (sameSide || pose.prop == .goblet) }
        if pair.contains("barbell") { return hasForearm }
        return sameSide && a.contains("arm") == b.contains("arm")
    }

    private mutating func collisions(_ s: ExercisePose.Skeleton, _ step: Int) {
        let parts = parts(s).sorted { $0.key < $1.key }, pads = pose.pads?.count ?? 0, own = pose.tubes?.count ?? 0
        let strapped = pose.band == true ? ["near shin", "far shin"] : pose.cable?.hand == .ankle ? ["near shin"] : []
        for (i, a) in parts.enumerated() {
            let points = Self.points(a.value.a, a.value.b), r = a.value.r, isArm = a.key.contains("arm"), isLeg = a.key.hasSuffix("thigh") || a.key.hasSuffix("shin")
            for b in parts[(i + 1)...] where !belong(a.key, b.key) {
                keep("\(a.key) is inside \(b.key)", points.map { ExercisePose.cone($0, b.value.a, b.value.b, b.value.r, b.value.r) }.min()! - r, above: -0.005, step)
            }
            if !["thigh", "upper arm", "head"].contains(where: a.key.hasSuffix) {
                keep("\(a.key) is inside the trunk", points.map(s.trunk.distance).min()! - r, above: -0.012, step)
            }
            for (n, pad) in s.blocks.prefix(pads).enumerated() {
                keep("\(a.key) is inside pads[\(n)]", points.map { Self.distance($0, pad) }.min()! - r, above: -0.012, step)
            }
            if pose.bench != nil {
                keep("\(a.key) is inside the bench", points.map { Self.distance($0, s.blocks[pads]) }.min()! - r, above: isLeg ? -0.016 : -0.005, step)
            }
            // The rods after the pose's own are the ones the hands hold or the ankles wear.
            for (n, rod) in s.rods.enumerated() where !((isArm || strapped.contains(a.key)) && n >= own) {
                keep("\(a.key) is inside \(n < own ? "tubes[\(n)]" : "the bar, handle or cable")", points.map { ExercisePose.cone($0, rod.a, rod.b, rod.r, rod.r) }.min()! - r, above: -0.005, step)
            }
            keep("\(a.key) is inside the floor", points.map(\.y).min()! - r, above: -0.005, step)
            if isArm || isLeg && pose.cable?.hand == .ankle && a.key != "near shin", let cable = s.cable { // up to 20 cm before the handle
                let free = Self.points(cable.a, mix(cable.a, cable.b, t: max(0, 1 - 0.2 / length(cable.b - cable.a))), 60)
                keep("the cable runs through \(a.key)", free.map { ExercisePose.cone($0, a.value.a, a.value.b, r, r) }.min()! - cable.r, above: 0, step)
            }
        }
        let spine = (0...20).map { s.trunk.place([0, 0.05 + 0.37 * Double($0) / 20, 0]) }
        for (n, pad) in s.blocks.prefix(pads).enumerated() {
            keep("the trunk is inside pads[\(n)]", spine.map { Self.distance($0, pad) }.min()! - 0.075, above: -0.012, step)
        }
        if let bench = pose.bench { keep("the trunk is inside the bench", bench.surface.map(s.trunk.distance).min()!, above: -0.02, step) }
        if let cable = pose.cable {
            let q = cable.pulley, hands = s.sides.map(\.hand)
            let reach = s.sides.flatMap { Self.points($0.shoulder, $0.elbow) + Self.points($0.elbow, $0.hand) } + (cable.hand == .both ? Self.points(hands[0], hands[1]) : [])
            keep("the arms or the handle are inside the cable's column", reach.map { ExercisePose.cone($0, [q.x, 0, q.z], q, 0.026, 0.026) }.min()! - 0.05, above: 0, step)
        }
        if let cable = s.cable {
            keep("the cable runs through the trunk", Self.points(cable.a, mix(cable.a, cable.b, t: 0.9), 40).map(s.trunk.distance).min()!, above: 0, step)
        }
        let ground = Self.points([s.trunk.pelvis.x - 0.7, 0, 0], [s.trunk.pelvis.x + 0.7, 0, 0], 28)
        keep("the trunk is inside the floor", ground.map(s.trunk.distance).min()!, above: -0.01, step)
    }

    // MARK: Contacts

    static let contactNames = ["feet:floor", "near_foot:floor", "far_foot:floor", "near_foot:bench", "far_foot:bench", "near_shin:bench",
                               "far_shin:bench", "near_hand:bench", "far_hand:bench", "back:bench", "bar:hips", "hands:bar"]

    private mutating func contacts(_ s: ExercisePose.Skeleton, _ step: Int) {
        for contact in pose.contacts {
            let isSoft = contact.contains("shin") || contact.contains("back")
            for gap in gaps(contact, s) {
                keep("contact \(contact) presses in", gap, above: isSoft ? -0.02 : -0.012, step)
                if gap > 0.012 { hit("contact \(contact) leaves a gap", gap * 100, "cm", step) }
            }
        }
    }

    private func gaps(_ contact: String, _ s: ExercisePose.Skeleton) -> [Double] {
        let bench = s.blocks.dropFirst(pose.pads?.count ?? 0).first
        let sides = contact.hasPrefix("near") ? [s.sides[0]] : contact.hasPrefix("far") ? [s.sides[1]] : s.sides
        guard let part = contact.split(separator: ":").first?.split(separator: "_").last else { return [] }
        switch (part, bench) {
        case ("feet", _), ("foot", nil): return sides.map { Self.shoe($0, on: 0) }
        case ("foot", let bench?):
            if contact.hasSuffix("floor") { return sides.map { Self.shoe($0, on: 0) } }
            return sides.map { Self.shoe($0, on: pose.bench!.top) { abs($0.x - bench.center.x) < bench.half.x } }
        case ("shin", let bench?):
            return sides.map { max(Self.distance($0.knee, bench) - 0.05, Self.distance(mix($0.knee, $0.ankle, t: 0.6), bench) - 0.045) }
        case ("hand", let bench?): return sides.flatMap { side in [0.03, 0.145].map { Self.distance(side.hand + [$0, -0.028, 0], bench) } }
        case ("back", _): return [pose.bench?.surface.map(s.trunk.distance).min() ?? 9]
        case ("hands", _): return sides.map { hypot($0.hand.x - (pose.pullupBar?.x ?? 9), $0.hand.y - (pose.pullupBar?.y ?? 9)) }
        case ("bar", _):
            guard let bar = s.bar else { return [9] }
            return [Self.points(bar - [0, 0, 0.15], bar + [0, 0, 0.15]).map { p in
                min(s.trunk.distance(p), s.sides.map { ExercisePose.cone(p, $0.hip, $0.knee, 0.074, 0.066) }.min()!)
            }.min()! - 0.014]
        default: return [9]
        }
    }

    /// The lowest point of a shoe over a level surface.
    private static func shoe(_ s: ExercisePose.Skeleton.Side, on top: Double, where isOver: (Point) -> Bool = { _ in true }) -> Double {
        (0...20).map { n -> Double in
            let t = Double(n) / 20, c = s.ankle + s.toes * (-0.022 + 0.167 * t) - s.instep * (0.035 + 0.017 * t)
            guard isOver(c) else { return 9 }
            return max(c.y - (0.05 - 0.014 * t), s.instep.y > 0 ? c.y - s.instep.y * (0.043 - 0.017 * t) : -9) - top
        }.min()!
    }

    // MARK: Joints and motion

    private mutating func limits(_ s: ExercisePose.Skeleton, _ step: Int) {
        for (name, i) in zip(Self.names, s.sides) {
            if i.armMiss > 0.01 { hit("\(name) hand falls short of its target", i.armMiss * 100, "cm", step) }
            if i.legMiss > 0.01 { hit("\(name) foot or knee falls short of its target", i.legMiss * 100, "cm", step) }
            let elbow = 180 - Self.degrees(i.elbow - i.shoulder, i.hand - i.elbow), knee = 180 - Self.degrees(i.knee - i.hip, i.ankle - i.knee)
            if elbow < 28 { hit("\(name) elbow is folded below 28°", 28 - elbow, "°", step) }
            if knee < 40 { hit("\(name) knee is folded below 40°", 40 - knee, "°", step) }
        }
        let neck = Self.degrees(s.headUp, s.chestUp)
        if neck > 50 { hit("the head is bent more than 50° from the trunk", neck - 50, "°", step) }
    }

    /// Between two of 60 steps nothing turns more than 12° or moves more than 5 cm.
    private mutating func continuity(_ a: ExercisePose.Skeleton, _ b: ExercisePose.Skeleton, _ step: Int) {
        var turns = [("the trunk", a.trunk.up, b.trunk.up), ("the chest", a.chestUp, b.chestUp), ("the head", a.headUp, b.headUp)], moves = [("the pelvis", a.trunk.pelvis, b.trunk.pelvis)]
        for (n, name) in Self.names.enumerated() {
            let p = a.sides[n], q = b.sides[n]
            turns += [("\(name) thigh muscles", p.thighFront, q.thighFront), ("\(name) calf", p.shinFront, q.shinFront),
                      ("\(name) forearm muscles", p.forearmBack, q.forearmBack), ("\(name) upper arm muscles", p.upperArmFront, q.upperArmFront),
                      ("\(name) hand", p.knuckles, q.knuckles), ("\(name) toes", p.toes, q.toes), ("\(name) instep", p.instep, q.instep)]
            moves += [("\(name) deltoid", p.deltoidEnd - p.shoulder, q.deltoidEnd - q.shoulder), ("\(name) elbow", p.elbow, q.elbow),
                      ("\(name) hand", p.hand, q.hand), ("\(name) knee", p.knee, q.knee), ("\(name) ankle", p.ankle, q.ankle)]
        }
        for (name, p, q) in turns where Self.degrees(p, q) > 12 { hit("\(name) turns in a jump", Self.degrees(p, q), "°", step) }
        for (name, p, q) in moves where simd_distance(p, q) > 0.05 { hit("\(name) moves in a jump", simd_distance(p, q) * 100, "cm", step) }
    }

    // MARK: Geometry

    private static func points(_ a: Point, _ b: Point, _ count: Int = 20) -> [Point] { (0...count).map { mix(a, b, t: Double($0) / Double(count)) } }

    private static func degrees(_ a: Point, _ b: Point) -> Double { acos(min(1, max(-1, dot(normalize(a), normalize(b))))) * 180 / .pi }

    private static func distance(_ p: Point, _ block: ExercisePose.Skeleton.Block) -> Double {
        let q = p - block.center, c = cos(block.angle), s = sin(block.angle)
        let d = abs(Point(q.x * c + q.y * s, q.y * c - q.x * s, q.z)) - block.half
        return length(simd_max(d, .zero)) + min(d.max(), 0)
    }
}
