import Foundation

// MARK: - Bike race speed (a planned bike leg without a goal time)
//
// Cycling has no threshold speed, so the athlete's own riding has to say how fast a
// race goes. Every ride used is brought to one figure, its speed at IF 1, and a leg
// then runs at `atThreshold × IF^⅓`.
//
// The cube root is riding against the air alone (P ∝ v³). Rolling and climbing need
// less than the cube, so the real gain from more power is a little larger: speed scaled
// up from an easier ride errs on the slow side, never on the flattering one. Normalized
// power stands on both sides, because that is what an IF means; a steadier race than the
// training ride is again a little faster than this says.

struct BikeRaceSpeed: Equatable, Sendable {

    enum Source: Equatable, Sendable {
        /// The athlete's latest race with a bike leg.
        case race(Date)
        /// The median of this many long rides.
        case longRides(Int)
        /// 28 km/h, whatever the intensity: a population figure, not the athlete's.
        case typical
    }

    let source: Source
    /// Speed at IF 1, m/s; nil for the typical value.
    private let atThreshold: Double?

    static let typical = BikeRaceSpeed(source: .typical, atThreshold: nil)

    func metersPerSecond(intensity: Double) -> Double {
        atThreshold.map { $0 * cbrt(intensity) }
            ?? PlannedTSS.speedMPS(.bike, intensity: intensity, thresholds: PerformanceSnapshot())
    }

    /// Where the speed comes from, as it follows the number.
    var label: String {
        switch source {
        case .race(let date): "from your race on \(date.formatted(.dateTime.day().month(.abbreviated).year()))"
        case .longRides(let count): "from \(count) of your long rides, at race power"
        case .typical: "typical value"
        }
    }

    // MARK: Evidence

    /// One recorded ride, or the bike leg of a multisport session.
    struct Ride: Sendable {
        let date: Date
        let sport: String
        let distanceKm: Double
        let minutes: Double
        /// Minutes of the whole session, which is what a race is paced for.
        let sessionMinutes: Double
        let normalizedPower: Double?
        /// Nil when the recording saw no terrain, as indoors.
        let elevationGain: Double?

        var metersPerSecond: Double { distanceKm * 1000 / (minutes * 60) }

        /// Speed on the road under the athlete's own power, on a bike they would race.
        var isRoadRide: Bool {
            let key = sport.lowercased()
            return SportFamily(sportKey: sport) == .bike && distanceKm > 0 && minutes > 0
                && !["indoor", "virtual", "e_bike", "mountain"].contains { key.contains($0) }
        }
    }

    /// A race counts for a season and a half, so last year's edition still does.
    static let raceMaxAgeDays = 548
    static let raceMinKm = 10.0
    /// How far a ride on race day may be off the planned leg and still be the race.
    static let raceDistanceTolerance = 0.25

    static let rideMaxAgeDays = 365
    static let rideMinMinutes = 60.0
    /// Fewer say more about their courses than about the athlete.
    static let minRides = 5

    /// The speed from the latest of `races` (all-out races only), else from the long ones
    /// of `rides` when they and the athlete's FTP allow it, else the typical value.
    static func estimate(races: [Ride], rides: [Ride], ftp: Int?, today: Date) -> BikeRaceSpeed {
        func isRecent(_ ride: Ride, days: Int) -> Bool {
            ride.date <= today && ride.date >= today.addingTimeInterval(-Double(days) * 86_400)
        }
        /// Speed at today's FTP, off the watts the ride took.
        func fromPower(_ ride: Ride) -> Double? {
            guard let ftp, ftp > 0, let power = ride.normalizedPower, power > 0 else { return nil }
            return ride.metersPerSecond * cbrt(Double(ftp) / power)
        }
        let race = races
            .filter { $0.isRoadRide && $0.distanceKm >= raceMinKm && isRecent($0, days: raceMaxAgeDays) }
            .max { ($0.date, $0.distanceKm) < ($1.date, $1.distanceKm) }
        if let race {
            // Without power the race itself says how hard it was: all out, for its length.
            let raced = RaceLoad.intensity(hours: race.sessionMinutes / 60, effort: .race)
            return BikeRaceSpeed(source: .race(race.date),
                                 atThreshold: fromPower(race) ?? race.metersPerSecond / cbrt(raced))
        }
        let long = rides
            .filter {
                $0.isRoadRide && $0.minutes >= rideMinMinutes && ($0.elevationGain ?? 0) > 0
                    && isRecent($0, days: rideMaxAgeDays)
            }
            .compactMap(fromPower).sorted()
        guard long.count >= minRides else { return typical }
        let mid = long.count / 2
        return BikeRaceSpeed(source: .longRides(long.count),
                             atThreshold: long.count.isMultiple(of: 2) ? (long[mid - 1] + long[mid]) / 2 : long[mid])
    }

    /// The ride that was the race whose bike leg measures `legKm`, among a day's rides:
    /// the closest one within `raceDistanceTolerance`. The calendar names the day a race,
    /// the distance tells the race from a spin on the same day.
    static func raceRide(among rides: [Ride], legKm: Double) -> Ride? {
        rides.filter { $0.isRoadRide && abs($0.distanceKm - legKm) <= raceDistanceTolerance * legKm }
            .min { abs($0.distanceKm - legKm) < abs($1.distanceKm - legKm) }
    }
}
