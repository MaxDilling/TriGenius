import Foundation

/// The athlete's heart-rate zone model: five zones, whatever the model. A display and
/// coaching choice only — training load is scored on LTHR and never reads it.
nonisolated struct HRZones: Equatable, Sendable {
    enum Model: String, CaseIterable, Identifiable, Sendable {
        case threshold, friel, maxHR = "max_hr", reserve = "hr_reserve", manual
        var id: Self { self }

        var title: String {
            switch self {
            case .threshold: "TriGenius"
            case .friel: "Friel"
            case .maxHR: "Max heart rate"
            case .reserve: "Heart rate reserve"
            case .manual: "My own"
            }
        }
    }

    var model: Model = .threshold
    /// The heart rates zones 2–5 begin at under `.manual`; kept while another model is chosen.
    var manualStarts: [Int] = []

    /// Where zones 2–5 begin, as a share of max HR or of the heart-rate reserve.
    static let maxHRStarts = [0.60, 0.70, 0.80, 0.90]
    /// Friel's zones as a share of LTHR; his 5a, 5b and 5c are one zone 5.
    static func frielStarts(_ family: SportFamily) -> [Double] {
        family == .bike ? [0.81, 0.90, 0.94, 1.00] : [0.85, 0.90, 0.95, 1.00]
    }

    static func isValid(_ starts: [Int]) -> Bool {
        starts.count == 4 && starts[0] > 0 && zip(starts, starts.dropFirst()).allSatisfy(<)
    }

    /// Upper bounds of z1…z4 in bpm; nil while a value the model needs is unknown.
    func upperBounds(snapshot: PerformanceSnapshot, family: SportFamily) -> [Double]? {
        let lthr = snapshot.thresholdHR(for: family).map(Double.init).flatMap { $0 > 0 ? $0 : nil }
        let maxHR = snapshot.maxHR.map(Double.init).flatMap { $0 > 0 ? $0 : nil }
        switch model {
        case .threshold:
            return lthr.map { lthr in TSSConstants.hrZoneUpperFractionsOfLTHR.map { $0 * lthr } }
        case .friel:
            return lthr.map { lthr in Self.bounds(starts: Self.frielStarts(family).map { $0 * lthr }) }
        case .maxHR:
            return maxHR.map { maxHR in Self.bounds(starts: Self.maxHRStarts.map { $0 * maxHR }) }
        case .reserve:
            guard let maxHR, let rest = snapshot.restingHR, rest > 0, rest < maxHR else { return nil }
            return Self.bounds(starts: Self.maxHRStarts.map { rest + $0 * (maxHR - rest) })
        case .manual:
            return Self.isValid(manualStarts) ? Self.bounds(starts: manualStarts.map(Double.init)) : nil
        }
    }

    /// These models say where a zone begins, and a reading is a whole beat: the bound sits
    /// half a beat below the first one in the zone, so exactly 100 % of LTHR is zone 5.
    private static func bounds(starts: [Double]) -> [Double] {
        starts.map { ($0 - 1e-6).rounded(.up) - 0.5 }
    }

    /// Whether stored bounds came from the `.threshold` model — the only ones the zone
    /// midpoints of `TSSConstants` describe. A row from before bounds were stored did.
    static func isThresholdModel(_ bounds: [Double]?) -> Bool {
        guard let bounds else { return true }
        let fractions = TSSConstants.hrZoneUpperFractionsOfLTHR
        guard bounds.count == 4, bounds[3] > 0 else { return false }
        return zip(bounds, fractions).allSatisfy { abs($0 / bounds[3] - $1 / fractions[3]) < 0.0005 }
    }

    // MARK: Storage — one string, so model and values reach another device together

    static let storageKey = "hr_zones"

    var stored: String { ([model.rawValue] + manualStarts.map(String.init)).joined(separator: ",") }

    init(model: Model = .threshold, manualStarts: [Int] = []) {
        self.model = model
        self.manualStarts = manualStarts
    }

    init(stored: String?) {
        let parts = (stored ?? "").split(separator: ",").map(String.init)
        model = parts.first.flatMap(Model.init) ?? .threshold
        manualStarts = parts.dropFirst().compactMap(Int.init)
    }

    static var current: HRZones { HRZones(stored: UserDefaults.standard.string(forKey: storageKey)) }
}
