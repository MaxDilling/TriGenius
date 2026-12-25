import SwiftUI

extension View {
    /// The capsule of a filter or toggle in a row of them, filled while it is on.
    func filterChip(isOn: Bool) -> some View {
        font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(isOn ? Color.accentColor : Color.appTertiaryBackground, in: Capsule())
    }
}
