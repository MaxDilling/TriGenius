import SwiftUI

/// The large value above a detail chart, with its series' colour and unit.
struct ReadoutHeader<Trailing: View>: View {
    let color: Color
    /// Nil without a reading.
    let value: String?
    var unit: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(value ?? "—").font(.largeTitle.bold()).monospacedDigit()
            if let unit { Text(unit).font(.subheadline).foregroundStyle(.secondary) }
            trailing
        }
    }
}
