import Foundation
import simd
import Testing
@testable import TriGenius

// Pins `Analytics/ExercisePose.swift`. Expected values are hand-computed: the ease is
// ½ − ½·cos(πx); the two-bone limbs use a 3-4-5 triangle, so the joint lands at
// (3.2, ±2.4) for a target 5 away; a Catmull-Rom curve through two keyframes passes
// their mean halfway. `PoseCheck` holds every bundled pose to its contacts.

private func pose(props: String = "", pelvis: String = "\"pelvis\": [0, 0.5]", hand: String = "{ \"at\": [0.1, 1.3, 0.3] }", torso: [Double] = [90],
                  pitch: Double = 0) throws -> ExercisePose {
    let keys = torso.map { """
        { \(pelvis), "torso": \($0), "head": 90, "hands": [\(hand)], "feet": [{ "ankle": [0, 0.08, 0.1], "pitch": \(pitch) }] }
        """ }
    let json = """
    { "yaw": 30, "tempo": [2, 1, 2, 1], "elbow": [[0, -1, 0]], "knee": [[1, 0, 0]], \(props) "contacts": [],
      "keys": [\(keys.joined(separator: ","))] }
    """
    return try ExercisePoses.decoder.decode(ExercisePose.self, from: Data(json.utf8))
}

private func close(_ a: Double, _ b: Double, within tolerance: Double = 1e-9) -> Bool { abs(a - b) < tolerance }

private func close<V: SIMD>(_ a: V, _ b: V, within tolerance: Double = 1e-9) -> Bool where V.Scalar == Double {
    a.indices.allSatisfy { close(a[$0], b[$0], within: tolerance) }
}

// MARK: Time

/// Tempo [2, 1, 2, 1]: 1 s in is halfway out, ease(0.5) = 0.5.
@Test func halfwayThroughTheMoveOutIsHalfProgress() throws {
    #expect(close(try pose().progress(at: 1), 0.5))
}

@Test func theHoldAtTheEndStaysAtTheLastKeyframe() throws {
    #expect(try pose().progress(at: 2.5) == 1)
}

/// 4 s in: 1 s into the 2 s move back, 1 − ease(0.5) = 0.5.
@Test func halfwayBackIsHalfProgress() throws {
    #expect(close(try pose().progress(at: 4), 0.5))
}

/// −1 s wraps to 5 s of the 6 s loop: the hold at the start.
@Test func timeBeforeTheLoopWrapsAround() throws {
    #expect(try pose().progress(at: -1) == 0)
}

// MARK: Two-bone IK

@Test func theJointBendsTowardTheHint() {
    let limb = ExercisePose.twoBone(root: .zero, target: [5, 0, 0], 4, 3, hint: [0, 1, 0])
    #expect(close(limb.joint, [3.2, 2.4, 0]))
}

@Test func anOppositeHintMirrorsTheJoint() {
    let limb = ExercisePose.twoBone(root: .zero, target: [5, 0, 0], 4, 3, hint: [0, -1, 0])
    #expect(close(limb.joint, [3.2, -2.4, 0]))
}

/// Segments of 4 and 3 reach 7 at most (less the 1e-4 that keeps the joint defined).
@Test func anUnreachableTargetLeavesTheLimbStraightTowardIt() {
    let limb = ExercisePose.twoBone(root: .zero, target: [10, 0, 0], 4, 3, hint: [0, 1, 0])
    #expect(close(limb.end, [7 - 1e-4, 0, 0]))
}

// MARK: Keyframes

@Test func twoKeyframesBlendToTheirMeanHalfway() throws {
    let keys = try pose(torso: [0, 90]).keys
    #expect(close(ExercisePose.blend(keys, at: 0.5).torso, 45))
}

@Test func theLastKeyframeIsReachedExactly() throws {
    let keys = try pose(torso: [0, 30, 90]).keys
    #expect(close(ExercisePose.blend(keys, at: 1).torso, 90))
}

// MARK: Skeleton

/// One hand entry stands for both sides, z outward.
@Test func oneHandIsMirroredToTheFarSide() throws {
    let sides = try pose().skeleton(at: 0).sides
    #expect(close(sides[0].hand, [0.1, 1.3, 0.3]) && close(sides[1].hand, [0.1, 1.3, -0.3]))
}

/// Torso 90° from a pelvis at (0, 0.5): shoulders 0.5 above it.
@Test func theShouldersSitATorsoAboveThePelvis() throws {
    #expect(close(try pose().skeleton(at: 0).shoulders, [0, 1, 0]))
}

@Test func aBarbellSitsBetweenTheHands() throws {
    let bar = try pose(props: "\"prop\": \"barbell\",").skeleton(at: 0).bar
    #expect(bar.map { close($0, [0.1, 1.3, 0]) } == true)
}

/// Lying down, the height of the shoulders is solved: the back presses 5 mm into the
/// bench.
@Test func shouldersWithoutAHeightRestOnTheBench() throws {
    let lying = try pose(props: "\"bench\": { \"x\": 0, \"top\": 0.45, \"half_length\": 0.6, \"half_width\": 0.15 },",
                         pelvis: "\"shoulders\": [-0.2]", torso: [180])
    let trunk = try lying.skeleton(at: 0).trunk, bench = try #require(lying.bench)
    #expect(close(try #require(bench.surface.map(trunk.distance).min()), -0.005, within: 1e-5))
}

/// A bar on the hips touches the body: 14 mm from its centre to the nearest surface.
@Test func aBarOnTheHipsRestsOnTheBody() throws {
    let s = try pose(props: "\"prop\": \"barbell\",", hand: "{ \"hips\": [0.08, 0.27] }").skeleton(at: 0)
    let bar = try #require(s.bar)
    let gap = [0, 0.04, 0.08, 0.12, 0.15].flatMap { z -> [Double] in
        let p: SIMD3<Double> = [bar.x, bar.y, z]
        return [s.trunk.distance(p)] + s.sides.map { ExercisePose.cone(p, $0.hip, $0.knee, 0.074, 0.066) }
    }.min()
    #expect(close(try #require(gap), 0.014, within: 1e-5))
}

/// Torso 0°, rolled by 90°: the chest turns from down to the viewer, so the near hip is
/// 0.1 above the pelvis and the toes of a foot pointing down (pitch −90°) face the viewer.
@Test func aRolledBodyLiesOnItsFarSide() throws {
    let s = try pose(pelvis: "\"roll\": 90, \"pelvis\": [0, 0.5]", torso: [0], pitch: -90).skeleton(at: 0)
    #expect(close(s.trunk.front, [0, 0, 1]) && close(s.sides[0].hip, [0, 0.6, 0]) && close(s.sides[0].toes, [0, 0, 1]))
}

@Test func aPelvisWithAZMovesTheBodySideways() throws {
    let s = try pose(pelvis: "\"pelvis\": [0, 0.5, 0.3]").skeleton(at: 0)
    #expect(close(s.shoulders, [0, 1, 0.3]) && close(s.sides[1].hip, [0, 0.5, 0.2]))
}

/// A spine of 0.5 bent evenly by 90° is a quarter circle of radius 0.5 / (π/2) = 1/π: the
/// shoulders are 1/π up and 1/π toward the near side, the spine there lies along z.
@Test func aLeaningSpineBendsOverLevelHips() throws {
    let s = try pose(pelvis: "\"lean\": 90, \"pelvis\": [0, 0.5]").skeleton(at: 0), r = 1 / Double.pi
    #expect(close(s.shoulders, [0, 0.5 + r, r]) && close(s.chestUp, [0, 0, 1]) && close(s.sides[0].hip, [0, 0.5, 0.1]))
}

/// The spine halfway up a trunk rounded by 60°, measured from the bent and the straight one.
@Test func theTrunksSurfaceFollowsTheBend() throws {
    let bent = try pose(pelvis: "\"curl\": 60, \"pelvis\": [0, 0.5]").skeleton(at: 0).trunk, straight = try pose().skeleton(at: 0).trunk
    #expect(close(bent.distance(bent.place([0.2, 0.25, 0.1])), straight.distance(straight.place([0.2, 0.25, 0.1]))))
}

@Test func aShrugLiftsTheShoulderJoints() throws {
    let s = try pose(pelvis: "\"shrug\": 0.05, \"pelvis\": [0, 0.5]").skeleton(at: 0)
    #expect(close(s.sides[0].shoulder, [0, 1.05, 0.172]))
}

// MARK: Pads

/// Torso 0° from a pelvis at (0, 0.5): front points down, along points +x, so
/// (−0.1, 0.5) lands at (0.5, 0.6), turned by −90°.
@Test func aPadOnTheTorsoTurnsWithIt() throws {
    let props = "\"pads\": [{ \"on\": \"torso\", \"center\": [-0.1, 0.5, 0.1], \"half\": [0.1, 0.1, 0.1] }],"
    let pad = try #require(try pose(props: props, torso: [0]).skeleton(at: 0).blocks.first)
    #expect(close(pad.center, [0.5, 0.6, 0.1]) && close(pad.angle, -.pi / 2))
}

/// Pitch 90° at an ankle (0, 0.08): forward points up, up points −x, so (0.1, −0.08)
/// lands at (0.08, 0.18).
@Test func aPadOnTheFeetTurnsWithTheFoot() throws {
    let props = "\"pads\": [{ \"on\": \"feet\", \"center\": [0.1, -0.08, 0], \"half\": [0.1, 0.1, 0.1] }],"
    let pad = try #require(try pose(props: props, pitch: 90).skeleton(at: 0).blocks.first)
    #expect(close(pad.center, [0.08, 0.18, 0]))
}

// MARK: Bundled poses

@Test func everyBundledPoseDecodes() throws {
    let url = try #require(Bundle.main.url(forResource: "exercise-poses", withExtension: "json"))
    let raw = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    #expect(Set(raw.keys).subtracting(ExercisePoses.all.keys) == [])
}

@Test(arguments: ExercisePoses.all.keys.sorted())
func everyPoseIsSound(id: String) throws {
    let pose = try #require(ExercisePoses.all[id])
    #expect(ExerciseLibrary.find(id: id) != nil)
    #expect(pose.contacts.allSatisfy(PoseCheck.contactNames.contains))
    let start = pose.skeleton(at: 0)
    #expect(start.blocks.count <= FigureScene.maxBlocks && start.rods.count <= FigureScene.maxRods)
    #expect(PoseCheck.problems(of: pose) == [])
}

/// The camera shows at least half of the primary muscles the best angle would.
@Test(arguments: ExercisePoses.all.keys.sorted())
func everyPoseShowsItsMuscles(id: String) async throws {
    let share = try await PoseCamera.views(#require(ExercisePoses.all[id]), #require(ExerciseLibrary.find(id: id))).share
    #expect(share >= 0.5)
}
