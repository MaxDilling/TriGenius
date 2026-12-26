import Foundation
import Testing
@testable import TriGenius

// Pins `Analytics/Deload.swift`: which sessions are lightened, and by how much.

@MainActor
struct DeloadTests {
    private var thresholds: PerformanceSnapshot {
        var snapshot = PerformanceSnapshot()
        snapshot.lactateThrPaceSeconds = 300
        return snapshot
    }

    private func apply(_ steps: [[String: Any]], _ family: SportFamily, minutes: Int? = nil, meters: Double? = nil) -> [String: Any] {
        var data: [String: Any] = ["steps": steps]
        data["duration_minutes"] = minutes
        data["distance_meters"] = meters
        return Deload.apply(to: data, family: family, thresholds: thresholds)
    }

    private func steps(_ data: [String: Any]) -> [[String: Any]] { data["steps"] as? [[String: Any]] ?? [] }

    private func exercise(_ id: String, load: String? = nil, weights: [Double]) -> [String: Any] {
        var step: [String: Any] = ["type": "exercise", "exercise_id": id, "sets": weights.map { ["reps": 8, "weight_kg": $0] }]
        step["load"] = load
        return step
    }

    private func weights(_ step: [String: Any]) -> [Double] {
        (step["sets"] as? [[String: Any]] ?? []).compactMap { Coerce.double($0["weight_kg"]) }
    }

    // MARK: Strength

    @Test func halfTheSetsRoundedUpAtLeastOne() {
        let counts = [1, 2, 3, 4, 5].map { weights(steps(apply([exercise("back_squat", weights: Array(repeating: 60, count: $0))], .strength))[0]).count }
        #expect(counts == [1, 1, 2, 2, 3])
    }

    @Test func aPyramidKeepsItsShape() {
        #expect(weights(steps(apply([exercise("back_squat", weights: [40, 60, 80, 80, 60])], .strength))[0]) == [40, 80, 60])
    }

    @Test func anAutomaticWeightDropsTenPercentToTheEquipmentStep() {
        // Barbell 100 → 90, step 5 (≤ 7.5 % of 100). 62.5 → 56.25, step 2.5 → 57.5. 20 → 18 → 17.5.
        #expect([100, 62.5, 20].map { weights(steps(apply([exercise("back_squat", load: "auto", weights: [$0])], .strength))[0])[0] } == [90, 57.5, 17.5])
        // Dumbbells go in 2 kg: 24 → 21.6 → 22; 8 → 7.2 → 8, no lighter one is near enough.
        #expect([24, 8].map { weights(steps(apply([exercise("goblet_squat", load: "set", weights: [$0])], .strength))[0])[0] } == [22, 8])
    }

    @Test func aTypedWeightAndTheRepsStay() {
        let step = steps(apply([exercise("back_squat", weights: [100, 100])], .strength))[0]
        #expect(weights(step) == [100])
        #expect(Coerce.int((step["sets"] as? [[String: Any]])?[0]["reps"]) == 8)
    }

    @Test func aCircuitDoesHalfItsRounds() {
        func circuit(_ rounds: Int, sets: Int = 1) -> [String: Any] {
            ["type": "repeat", "repeat_count": rounds, "repeat_steps": [exercise("back_squat", load: "auto", weights: Array(repeating: 100, count: sets))]]
        }
        let four = steps(apply([circuit(4)], .strength))[0]
        #expect(four["repeat_count"] as? Int == 2)
        #expect(weights((four["repeat_steps"] as! [[String: Any]])[0]) == [90])
        #expect(steps(apply([circuit(3)], .strength))[0]["repeat_count"] as? Int == 2)
        // A single round has none to give: its sets are halved.
        let one = steps(apply([circuit(1, sets: 4)], .strength))[0]
        #expect(one["repeat_count"] as? Int == 1)
        #expect(weights((one["repeat_steps"] as! [[String: Any]])[0]).count == 2)
    }

    @Test func strengthDurationFollowsTheSets() {
        // 4 + 3 sets → 2 + 2: 60 min × 4/7 = 34.3.
        let data = apply([exercise("back_squat", weights: [60, 60, 60, 60]), exercise("hip_thrust", weights: [80, 80, 80])], .strength, minutes: 60)
        #expect(data["duration_minutes"] as? Int == 34)
    }

    @Test func strengthWithoutExercisesLastsHalfAsLong() {
        let data = apply([["type": "interval", "duration_seconds": 3600]], .strength, minutes: 60)
        #expect(steps(data)[0]["duration_seconds"] as? Int == 1800)
        #expect(data["duration_minutes"] as? Int == 30)
    }

    // MARK: Endurance

    @Test func onlyTheMainPartGetsShorter() {
        // 45 min × 0.65 = 29.25 → 30; 60 min in all → 45.
        let data = apply([["type": "warmup", "duration_seconds": 600], ["type": "interval", "duration_seconds": 2700, "target_low": 330],
                          ["type": "cooldown", "duration_seconds": 300]], .run, minutes: 60)
        #expect(steps(data).map { $0["duration_seconds"] as? Int } == [600, 1800, 300])
        #expect(steps(data)[1]["target_low"] as? Int == 330)
        #expect(data["duration_minutes"] as? Int == 45)
    }

    @Test func aRepeatBlockLosesRepeats() {
        let counts = [3, 4, 5, 6, 8, 10].map {
            steps(apply([["type": "repeat", "repeat_count": $0, "repeat_steps": [["type": "interval", "duration_seconds": 240]]]], .bike))[0]["repeat_count"] as? Int
        }
        #expect(counts == [2, 3, 3, 4, 5, 7])
    }

    @Test func twoRepeatsGetShorterWorkInstead() {
        // 20 min × 0.65 = 13; the recovery stays.
        let block = steps(apply([["type": "repeat", "repeat_count": 2, "repeat_steps": [
            ["type": "interval", "duration_seconds": 1200], ["type": "recovery", "duration_seconds": 300]]]], .bike))[0]
        #expect(block["repeat_count"] as? Int == 2)
        #expect((block["repeat_steps"] as? [[String: Any]])?.map { $0["duration_seconds"] as? Int } == [780, 300])
    }

    @Test func distancesRoundToWhatIsSwumOrRun() {
        // 10 km → 6.5 km; 400 m swim → 260 → 250.
        let run = apply([["type": "interval", "distance_meters": 10000]], .run, meters: 10000)
        #expect(steps(run)[0]["distance_meters"] as? Int == 6500)
        #expect(run["distance_meters"] as? Int == 6500)
        #expect(steps(apply([["type": "interval", "distance_meters": 400]], .swim))[0]["distance_meters"] as? Int == 250)
    }

    @Test func aSessionOfRecoveryAloneIsItsOwnMainPart() {
        #expect(steps(apply([["type": "recovery", "duration_seconds": 1800]], .run))[0]["duration_seconds"] as? Int == 1200)
    }

    @Test func otherSportsStayAsTheyAre() {
        #expect(steps(apply([["type": "interval", "duration_seconds": 3600]], .other))[0]["duration_seconds"] as? Int == 3600)
    }

    // MARK: When

    @Test func theStateDecidesAndAppliedIsNeverCutAgain() {
        let today = Calendar.current.startOfDay(for: .now)
        let recovery: Set = [TrainingVolume.weekStart(of: today)]
        func pending(_ state: Deload.State, _ weeks: Set<Date>, family: SportFamily = .run, date: Date? = nil) -> Bool {
            Deload.isPending(state, family: family, date: date ?? today, recovery: weeks)
        }
        #expect([.season, .on, .off, .applied].map { pending($0, recovery) } == [true, true, false, false])
        #expect([.season, .on, .off, .applied].map { pending($0, []) } == [false, true, false, false])
        #expect(!pending(.on, recovery, family: .other))
        #expect(!pending(.on, recovery, date: Calendar.current.date(byAdding: .day, value: -1, to: today)))
    }

    @Test func aRaceIsNeverLightened() {
        let today = Calendar.current.startOfDay(for: .now)
        let recovery: Set = [TrainingVolume.weekStart(of: today)]
        func plan(_ source: String) -> WorkoutRecord {
            WorkoutRecord(id: "\(source):1", source: source, date: today, sport: "running", name: "", isPlanned: true)
        }
        #expect(plan("local").awaitsDeload(recovery))
        #expect(!plan(TrainingDataStore.raceSource).awaitsDeload(recovery))
        #expect(!plan("garmin").awaitsDeload(recovery))
    }

    /// A day lightened on one device is no edit by the athlete, whatever weight it got.
    @Test func aLightenedPlanIsItsLightenedTemplate() {
        let template = WorkoutNormalizer.normalize(["sport": "strength", "name": "Gym", "steps": [exercise("back_squat", load: "auto", weights: [100, 100, 100, 100])]]).workoutData
        let lighter = Deload.apply(to: template, family: .strength, thresholds: thresholds)
        var plan = lighter
        plan["steps"] = PlanResolution.frozen(steps(lighter)).map { step in
            step.merging(["sets": [["reps": 8, "weight_kg": 95], ["reps": 8, "weight_kg": 95]]]) { $1 }
        }
        #expect(WorkoutNormalizer.content(plan, frozen: true) == WorkoutNormalizer.content(lighter, frozen: true))
        plan["steps"] = PlanResolution.frozen(steps(template))
        #expect(WorkoutNormalizer.content(plan, frozen: true) != WorkoutNormalizer.content(lighter, frozen: true))
    }
}
