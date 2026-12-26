import Foundation

/// The one format for an API cost: a reply often costs a fraction of a cent, so
/// small amounts keep up to four decimals ("$0.0042").
nonisolated enum USD {
    static func string(_ dollars: Double) -> String {
        if dollars > 0, dollars < 0.0001 { return "<$0.0001" }
        let decimals = dollars == 0 || dollars >= 0.1 ? 2 : dollars >= 0.01 ? 3 : 4
        return "$" + String(format: "%.\(decimals)f", dollars)
    }
}
