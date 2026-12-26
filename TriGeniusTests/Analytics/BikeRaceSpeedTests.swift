import Foundation
import Testing
@testable import TriGenius

// Golden-master pins for `Analytics/BikeRaceSpeed.swift`, hand-computed from
// v(IF) = v × (FTP / NP)^⅓ × IF^⅓. IF 0.729 is used throughout: its cube root is 0.9.

private let today = Date(timeIntervalSince1970: 1_780_000_000)

private func ride(_ kmh: Double, hours: Double = 1, watts: Double? = 200, daysAgo: Double = 30, sport: String = "road_biking",
                  sessionHours: Double? = nil, climb: Double? = 100) -> BikeRaceSpeed.Ride {
    .init(date: today.addingTimeInterval(-daysAgo * 86_400), sport: sport, distanceKm: kmh * hours, minutes: hours * 60,
          sessionMinutes: (sessionHours ?? hours) * 60, normalizedPower: watts, elevationGain: climb)
}

private func kmh(races: [BikeRaceSpeed.Ride] = [], rides: [BikeRaceSpeed.Ride] = [], ftp: Int? = 200, at intensity: Double = 0.729) -> Double {
    let speed = BikeRaceSpeed.estimate(races: races, rides: rides, ftp: ftp, today: today)
    return (speed.metersPerSecond(intensity: intensity) * 3.6 * 1e6).rounded() / 1e6
}

private func source(races: [BikeRaceSpeed.Ride] = [], rides: [BikeRaceSpeed.Ride] = [], ftp: Int? = 200) -> BikeRaceSpeed.Source {
    BikeRaceSpeed.estimate(races: races, rides: rides, ftp: ftp, today: today).source
}

@Test func bikeSpeed_raceWithPowerScalesOffItsWatts() {
    // 30 km/h at 200 W with FTP 200 → 30 at IF 1, × 0.9
    #expect(kmh(races: [ride(30)]) == 27)
}

@Test func bikeSpeed_isTheRaceSpeedAgainAtTheRacesOwnWatts() {
    // NP 145.8 W = IF 0.729
    #expect(kmh(races: [ride(32, watts: 145.8)]) == 32)
}

@Test func bikeSpeed_raceWithoutPowerIsReadOffTheRaceCurve() {
    // A 4 h session raced all out sits at IF 0.84: at 0.84 the speed is the race's own.
    #expect(kmh(races: [ride(32, hours: 1.5, watts: nil, sessionHours: 4)], at: 0.84) == 32)
}

@Test func bikeSpeed_theLatestRaceCounts() {
    let races = [ride(30, daysAgo: 300), ride(33, daysAgo: 60), ride(36, daysAgo: 500)]
    #expect(source(races: races) == .race(races[1].date))
}

@Test func bikeSpeed_aRaceOlderThanASeasonAndAHalfDoesNot() {
    #expect(source(races: [ride(30, daysAgo: 549)]) == .typical)
}

@Test func bikeSpeed_aRaceUnderTenKilometresDoesNot() {
    #expect(source(races: [ride(36, hours: 0.25)]) == .typical)
}

@Test func bikeSpeed_longRidesGiveTheirMedianAtRacePower() {
    // One stop-and-go and one downhill ride don't move the median of 24; × 0.9
    #expect(kmh(rides: [9, 23, 24, 25, 40].map { ride($0) }) == 21.6)
}

@Test func bikeSpeed_anEasyRideIsScaledByTheCubeRootOfItsPower() {
    // 100 W of FTP 200 → 20 × 2^⅓ = 25.198421 at IF 1
    #expect(kmh(rides: Array(repeating: ride(20, watts: 100), count: 5), at: 1) == 25.198421)
}

@Test func bikeSpeed_aRaceBeatsLongRides() {
    let race = ride(30)
    #expect(source(races: [race], rides: Array(repeating: ride(24), count: 9)) == .race(race.date))
}

@Test func bikeSpeed_fourLongRidesAreTooFew() {
    #expect(source(rides: Array(repeating: ride(24), count: 4)) == .typical)
}

@Test(arguments: ["indoor_cycling", "virtual_ride", "e_bike_fitness", "mountain_biking"])
func bikeSpeed_ridesOffTheRoadDontCount(sport: String) {
    #expect(sourceWithFifth(ride(24, sport: sport)) == .typical)
}

@Test func bikeSpeed_aRideThatSawNoTerrainIsIndoors() {
    #expect(sourceWithFifth(ride(24, climb: nil)) == .typical)
}

@Test func bikeSpeed_aRideWithoutPowerSaysNothing() {
    #expect(sourceWithFifth(ride(24, watts: nil)) == .typical)
}

@Test func bikeSpeed_aRideUnderAnHourIsNotLong() {
    #expect(sourceWithFifth(ride(24, hours: 0.9)) == .typical)
}

@Test func bikeSpeed_aRideOlderThanAYearIsOut() {
    #expect(sourceWithFifth(ride(24, daysAgo: 366)) == .typical)
}

/// Four rides that count and `other`: long rides only if it counts too.
private func sourceWithFifth(_ other: BikeRaceSpeed.Ride) -> BikeRaceSpeed.Source {
    source(rides: Array(repeating: ride(24), count: 4) + [other])
}

@Test func bikeSpeed_longRidesNeedAnFTP() {
    #expect(source(rides: Array(repeating: ride(24), count: 5), ftp: nil) == .typical)
}

@Test func bikeSpeed_typicalIs28WhateverTheIntensity() {
    #expect(kmh() == 28)
}

@Test func bikeSpeed_raceDayRideMatchesTheLegsDistance() {
    let rides = [ride(20, hours: 0.5), ride(32, hours: 1.375), ride(30, hours: 1.7)]   // 10, 44, 51 km
    #expect(BikeRaceSpeed.raceRide(among: rides, legKm: 40)?.distanceKm == 44)
}

@Test func bikeSpeed_aRaceDaySpinIsNotTheRace() {
    #expect(BikeRaceSpeed.raceRide(among: [ride(20, hours: 1)], legKm: 40) == nil)
}

@Test func raceLoad_bikeLegRunsAtTheAthletesSpeed() {
    // 30 km/h at IF 1; own IF 0.729 → 27 km/h, 54 km in 2 h, 0.729² × 2 × 100
    let speed = BikeRaceSpeed.estimate(races: [ride(30)], rides: [], ftp: 200, today: today)
    let leg = RaceLoad.legs([RaceLeg(sport: .bike, distanceMeters: 54_000, intensityFactor: 0.729)], effort: .race,
                            thresholds: PerformanceSnapshot(), bikeSpeed: speed)[0]
    #expect(abs(leg.minutes - 120) < 1e-6 && abs(leg.tss - 106.2882) < 1e-6 && leg.isEstimated && leg.bikeSpeed == speed)
}

@Test func raceLoad_aGoalTimeNeedsNoBikeSpeed() {
    let leg = RaceLoad.legs([RaceLeg(sport: .bike, distanceMeters: 40_000, goalMinutes: 70)], effort: .race,
                            thresholds: PerformanceSnapshot(), bikeSpeed: .typical)[0]
    #expect(leg.minutes == 70 && leg.bikeSpeed == nil)
}
