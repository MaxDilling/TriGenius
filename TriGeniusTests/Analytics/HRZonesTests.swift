import Foundation
import Testing
@testable import TriGenius

struct HRZonesTests {
    /// Run LTHR 170, bike 162, max 190, resting 50.
    private func snapshot(_ model: HRZones.Model, manual: [Int] = []) -> PerformanceSnapshot {
        var s = PerformanceSnapshot()
        (s.lactateThrHR, s.cyclingLactateThrHR, s.maxHR, s.restingHR) = (170, 162, 190, 50)
        s.hrZones = HRZones(model: model, manualStarts: manual)
        return s
    }

    private func bounds(_ model: HRZones.Model, _ family: SportFamily = .run, manual: [Int] = []) -> [Double]? {
        ZoneMetric.heartRate.upperBounds(snapshot: snapshot(model, manual: manual), family: family)
    }

    @Test func theDefaultIsTheThresholdModel() {
        #expect(HRZones(stored: nil) == HRZones(model: .threshold))
        #expect(PerformanceSnapshot().hrZones.model == .threshold)
        #expect(bounds(.threshold) == TSSConstants.hrZoneUpperFractionsOfLTHR.map { $0 * 170 })
    }

    @Test func eachModelsBounds() {
        // 144.5, 153, 161.5, 170 and 131.22, 145.8, 152.28, 162 round up to the first beat inside.
        #expect(bounds(.friel) == [144.5, 152.5, 161.5, 169.5])
        #expect(bounds(.friel, .bike) == [131.5, 145.5, 152.5, 161.5])
        #expect(bounds(.maxHR) == [113.5, 132.5, 151.5, 170.5])
        #expect(bounds(.reserve) == [133.5, 147.5, 161.5, 175.5])
        #expect(bounds(.manual, manual: [120, 140, 155, 170]) == [119.5, 139.5, 154.5, 169.5])
        #expect(bounds(.manual, manual: [120, 140, 140, 170]) == nil)
    }

    @Test func theFirstBeatOfAZoneIsInIt() {
        #expect(ZoneBucketing.seconds([(169, 1), (170, 10)], upperBounds: bounds(.friel) ?? []) == [0, 0, 0, 1, 10])
        #expect(ZoneMetric.heartRate.rangeText(zone: 0, bounds: [119.5, 139.5, 154.5, 169.5]) == "≤ 119 bpm")
        #expect(ZoneMetric.heartRate.rangeText(zone: 1, bounds: [119.5, 139.5, 154.5, 169.5]) == "120 – 139 bpm")
        #expect(ZoneMetric.heartRate.rangeText(zone: 4, bounds: [119.5, 139.5, 154.5, 169.5]) == "≥ 170 bpm")
    }

    @Test func aMissingInputGivesNoZones() {
        for model in HRZones.Model.allCases {
            var s = PerformanceSnapshot()
            s.hrZones = HRZones(model: model)
            #expect(ZoneMetric.heartRate.upperBounds(snapshot: s, family: .run) == nil)
        }
    }

    @Test func storageKeepsTheOwnValuesUnderAnotherModel() {
        let zones = HRZones(model: .friel, manualStarts: [120, 140, 155, 170])
        #expect(zones.stored == "friel,120,140,155,170")
        #expect(HRZones(stored: zones.stored) == zones)
    }

    @Test func loadIsTheSameUnderEveryModel() {
        let samples: ZoneSamples = [.heartRate: [(120, 1200), (150, 1200), (172, 600)]]
        let scores = HRZones.Model.allCases.map { model in
            var details: [String: Any] = ["sport": "hiking", "duration_minutes": 50]
            return TSSScoring.score(&details, snapshot: snapshot(model, manual: [100, 110, 120, 130]), zoneSamples: samples).tss
        }
        #expect(scores[0] != nil)
        #expect(Set(scores).count == 1)
    }

    /// Without LTHR the zones of another model must not be scored at this model's midpoints.
    @Test func zonesOfAnotherModelAreNeverScored() {
        var s = snapshot(.maxHR)
        s.lactateThrHR = nil
        var details: [String: Any] = ["sport": "hiking", "duration_minutes": 50]
        let samples: ZoneSamples = [.heartRate: [(150, 3000)]]
        #expect(TSSScoring.score(&details, snapshot: s, zoneSamples: samples).tss == nil)
        #expect(ZoneDistribution.zoneSeconds(details: details, metric: .heartRate) == [0, 0, 3000, 0, 0])

        s.hrZones = HRZones()
        ZoneBucketing.apply(samples, to: &details, snapshot: s)
        #expect(ZoneDistribution.zoneSeconds(details: details, metric: .heartRate) == nil)
    }

    @Test func theThresholdModelIsToldByItsProportions() {
        #expect(HRZones.isThresholdModel(nil))
        for lthr in 140...200 {
            var s = PerformanceSnapshot()
            s.lactateThrHR = lthr
            let rounded = ZoneMetric.heartRate.upperBounds(snapshot: s, family: .run)?.map { ($0 * 100).rounded() / 100 }
            #expect(HRZones.isThresholdModel(rounded))
            s.hrZones.model = .friel
            #expect(!HRZones.isThresholdModel(ZoneMetric.heartRate.upperBounds(snapshot: s, family: .run)))
        }
    }
}
