import Foundation

// MARK: - Clock formatting
//
// The app-wide text form of a span or a time of day. Paces and spans round to the
// nearest unit shown, so a value reads the same on every surface and in the prompt.

/// "m:ss" ⇄ seconds — paces and short spans.
nonisolated enum MMSS {
    static func format(_ seconds: Double) -> String { format(Int(seconds.rounded())) }

    static func format(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// `m:ss.d`, for a pool length or a split.
    static func tenths(_ seconds: Double) -> String {
        let t = Int((seconds * 10).rounded())
        return String(format: "%d:%02d.%d", t / 600, t % 600 / 10, t % 10)
    }

    /// `h:mm:ss` over an hour, else `m:ss`.
    static func elapsed(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? HMMSS.format(s) : format(s)
    }

    /// The pace over `meters` at a speed in m/s; nil without a speed.
    static func pace(speed: Double, over meters: Double) -> String? {
        speed > 0 ? format(meters / speed) : nil
    }

    /// "m:ss" → seconds; a bare number reads as whole minutes.
    static func parse(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        if parts.count == 2, let m = Int(parts[0]), let s = Int(parts[1]), s < 60, m >= 0, s >= 0 {
            return m * 60 + s
        }
        if parts.count == 1, let m = Int(parts[0]), m >= 0 { return m * 60 }
        return nil
    }
}

nonisolated enum HMMSS {
    static func format(_ seconds: Int) -> String {
        String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

/// A time of day as minutes after midnight — how plans, races and reminders store it.
nonisolated enum MinuteOfDay {
    /// "07:05".
    static func format(_ minute: Int) -> String {
        String(format: "%02d:%02d", minute / 60, minute % 60)
    }

    /// "HH:mm", with or without seconds, which are dropped.
    static func parse(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard (2...3).contains(parts.count), let h = Int(parts[0]), let m = Int(parts[1]),
              (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    static func of(_ date: Date) -> Int {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    static func date(_ minute: Int, on day: Date) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) ?? day
    }
}
