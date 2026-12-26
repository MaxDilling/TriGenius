import SwiftUI

// MARK: - Activity metrics
//
// The achieved summary, sport-aware. Each row is conditional, so a sparse
// record (e.g. a HealthKit workout) simply shows fewer rows. Self-computed
// values (normalized pace/power, cleaned swim distance) carry the ƒ icon;
// zones + feel are their own cards.

struct ActivityMetricsCard: View {
    let details: [String: Any]
    var title = "Activity"
    var extra: [DetailRow] = []

    var body: some View {
        let rows = metrics + extra
        if !rows.isEmpty {
            DetailRows(rows: rows)
                .cardTitle(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface()
        }
    }

    private var metrics: [DetailRow] {
        var rows: [DetailRow] = []
        let running = details["running"] as? [String: Any]
        let cycling = details["cycling"] as? [String: Any]
        let swimming = details["swimming"] as? [String: Any]

        if let hr = Coerce.int(details["avg_hr"]) {
            var value = "\(hr) bpm"
            if let maxHr = Coerce.int(details["max_hr"]) {
                value += " (max \(maxHr))"
            }
            rows.append(.init(label: "Avg HR", value: value, icon: "heart"))
        }
        if let cadence = Coerce.int(running?["avg_cadence_spm"]) {
            rows.append(.init(label: "Avg Cadence", value: "\(cadence) spm", icon: "figure.run"))
        } else if let cadence = Coerce.int(cycling?["avg_cadence_rpm"]) {
            rows.append(.init(label: "Avg Cadence", value: "\(cadence) rpm", icon: "bicycle"))
        }
        for (key, kind, label, icon): (String, WorkoutStreamModel.Kind, String, String) in [
            ("avg_vertical_oscillation_cm", .verticalOscillation, "Avg Vertical Oscillation", "arrow.up.and.down"),
            ("avg_ground_contact_time_ms", .groundContactTime, "Avg Ground Contact", "shoeprints.fill"),
            ("avg_stride_length_cm", .strideLength, "Avg Stride Length", "arrow.left.and.right"),
        ] {
            if let value = Coerce.double(running?[key]), value > 0 {
                rows.append(.init(label: label, value: kind.format(value), icon: icon))
            }
        }
        if let power = Coerce.int(cycling?["avg_power_w"]) ?? Coerce.int(running?["avg_power_w"]) {
            rows.append(.init(label: "Avg Power", value: "\(power) W", icon: "bolt"))
        }
        if let np = Coerce.double(cycling?["normalized_power_w"]), np > 0 {
            rows.append(.init(label: "Normalized Power", value: "\(Int(np)) W", icon: "function"))
        }
        if let pace = Coerce.double(running?["normalized_pace_s_per_km"]), pace > 0 {
            rows.append(.init(label: "Normalized Pace", value: MMSS.format(pace) + " /km", icon: "function"))
        }
        if let speed = Coerce.double(cycling?["avg_speed_kmh"]), speed > 0 {
            var value = String(format: "%.1f km/h", speed)
            if let maxSpeed = Coerce.double(cycling?["max_speed_kmh"]), maxSpeed > 0 {
                value += String(format: " (max %.1f)", maxSpeed)
            }
            rows.append(.init(label: "Avg Speed", value: value, icon: "speedometer"))
        }
        if let swolf = Coerce.int(swimming?["avg_swolf"]) {
            rows.append(.init(label: "Avg SWOLF", value: "\(swolf)", icon: "figure.pool.swim"))
        }
        if let pace = Coerce.string(swimming?["avg_pace_per_100m"]) {
            rows.append(.init(label: "Avg Pace", value: "\(pace) /100m", icon: "speedometer"))
        }
        if let cleaned = Coerce.double(swimming?["cleaned_distance_m"]),
           let garmin = Coerce.double(swimming?["garmin_distance_m"]), garmin > 0, cleaned > 0 {
            let pct = Int(((garmin / cleaned) - 1) * 100)
            rows.append(.init(label: "Cleaned lengths",
                              value: "\(Int(cleaned)) m (Garmin \(Int(garmin)) m, \(pct >= 0 ? "+" : "")\(pct)%)",
                              icon: "function"))
        }
        if let gain = Coerce.int(details["elevation_gain_m"]), gain > 0 {
            var value = "↑ \(gain) m"
            if let loss = Coerce.int(details["elevation_loss_m"]), loss > 0 {
                value += "   ↓ \(loss) m"
            }
            rows.append(.init(label: "Elevation", value: value, icon: "mountain.2"))
        }
        if let kcal = Coerce.int(details["calories"]) {
            rows.append(.init(label: "Calories", value: "\(kcal) kcal", icon: "flame"))
        }
        return rows
    }
}
