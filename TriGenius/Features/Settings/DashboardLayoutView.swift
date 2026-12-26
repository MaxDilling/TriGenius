import SwiftUI

// MARK: - Dashboard layout
//
// Settings → Dashboard Layout: toggle and reorder the sections
// (`AppSettings.dashboardLayout`), then pick and order the Pinned section's cards
// (`AppSettings.pinnedCards`) out of every `StatCard`. The dashboard header is fixed and
// not listed here. The dashboard's own edit mode moves and removes in place, so its "+"
// lists only what can be added.

struct DashboardLayoutView: View {
    @ObservedObject var settings: AppSettings
    var addsOnly = false

    var body: some View {
        List {
            if addsOnly { hiddenSections } else { layout }

            ForEach(StatCard.groups, id: \.title) { group in
                let unpinned = group.cards.filter { !settings.pinnedCards.contains($0) }
                if !unpinned.isEmpty {
                    Section(group.title) {
                        // Another identity than a pinned row, or a card just pinned gets no drag handle.
                        ForEach(unpinned, id: \.title) { card in
                            row(card.title, isAdded: false) { settings.togglePin(card) }
                        }
                    }
                }
            }
        }
        .navigationTitle(addsOnly ? "Add to Dashboard" : "Dashboard Layout")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.editMode, .constant(.active))
        #endif
    }

    @ViewBuilder private var hiddenSections: some View {
        let hidden = settings.dashboardLayout.filter { !$0.isVisible && settings.isOffered($0.section) }
        if !hidden.isEmpty {
            Section("Sections") {
                ForEach(hidden) { item in
                    row(item.section.displayName, isAdded: false) {
                        guard let index = settings.dashboardLayout.firstIndex(where: { $0.id == item.id }) else { return }
                        settings.dashboardLayout[index].isVisible = true
                    }
                }
            }
        }
    }

    private var layout: some View {
        let sections = $settings.dashboardLayout.filter { settings.isOffered($0.wrappedValue.section) }
        return Group {
            Section {
                ForEach(sections) { $item in
                    Toggle(isOn: $item.isVisible) {
                        Label(item.section.displayName, systemImage: item.section.icon)
                    }
                }
                .onMove { source, target in
                    settings.dashboardLayout.move(source.map { sections[$0].id },
                                                  before: target < sections.count ? sections[target].id : nil,
                                                  isShown: { settings.isOffered($0.section) })
                }
            } header: {
                Text("Sections")
            } footer: {
                Text("Drag to reorder. Hiding the AI summary also skips its LLM call.")
            }

            Section("Pinned") {
                ForEach(settings.pinnedCards) { card in
                    row(card.title, isAdded: true) { settings.togglePin(card) }
                }
                    .onMove { settings.pinnedCards.move(fromOffsets: $0, toOffset: $1) }
            }
        }
    }

    private func row(_ title: String, isAdded: Bool, toggle: @escaping () -> Void) -> some View {
        Button { withAnimation(.default, toggle) } label: {
            Label {
                Text(title).foregroundStyle(.primary)
            } icon: {
                Image(systemName: isAdded ? "minus.circle.fill" : "plus.circle.fill")
                    .foregroundStyle(isAdded ? Theme.Palette.danger : Theme.Palette.success)
            }
        }
        .buttonStyle(.plain)
    }
}
