import SwiftUI

/// Rows with a hairline between them, `inset` from the leading edge.
struct DividedRows<Items: RandomAccessCollection, Row: View>: View where Items.Element: Identifiable {
    private let items: Items
    private let inset: CGFloat
    private let row: (Items.Element) -> Row

    init(_ items: Items, inset: CGFloat = 0, @ViewBuilder row: @escaping (Items.Element) -> Row) {
        self.items = items
        self.inset = inset
        self.row = row
    }

    var body: some View {
        ForEach(items) { item in
            if item.id != items.first?.id { Divider().padding(.leading, inset) }
            row(item)
        }
    }
}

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
            DividedRows(rows) { row in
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
