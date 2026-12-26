import SwiftUI

/// One figure of a detail card.
struct DetailRow: Identifiable {
    let label: String
    let value: String
    let icon: String
    var id: String { label }
}

/// A card's figures: label and icon leading, value trailing, divided by hairlines.
struct DetailRows: View {
    let rows: [DetailRow]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider() }
                HStack {
                    Label(row.label, systemImage: row.icon).font(.subheadline)
                    Spacer()
                    Text(row.value)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.vertical, Theme.Spacing.s)
            }
        }
    }
}
