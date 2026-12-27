import SwiftUI

// MARK: - Tab bar editor
//
// The phone tab bar's editor, a sheet from the More page and Settings → Tab Bar. It
// works on a draft shown as a miniature bar: applying each step at once could take
// away the tab the sheet was opened from.

struct TabBarEditorView: View {
    @ObservedObject var settings: AppSettings
    @State private var bar: [AppArea]
    @Environment(\.dismiss) private var dismiss

    init(settings: AppSettings) {
        self.settings = settings
        _bar = State(initialValue: settings.shownTabBar)
    }

    private var isFull: Bool { bar.count >= AppArea.maxTabBarCount }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    preview
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    ForEach(bar) { area in
                        row(area, action: AppArea.fixedTabs.contains(area) ? nil : .remove)
                    }
                    .onMove { bar.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    Text("Tab Bar")
                } footer: {
                    Text("Drag to reorder. Dashboard and Coach always stay.")
                }

                Section {
                    // Another identity than in the bar's section, or a row that changes
                    // sections keeps its cell and gets no drag handle.
                    ForEach(AppArea.tabs.filter { $0.isOffered && !bar.contains($0) }, id: \.title) { area in
                        row(area, action: .add)
                    }
                } header: {
                    Text("More")
                } footer: {
                    if isFull { Text("The tab bar is full. Remove a tab to add another.") }
                }

                Button("Reset to Default") { withAnimation { bar = AppArea.defaultTabBar } }
                    .disabled(bar == AppArea.defaultTabBar)
            }
            .navigationTitle("Edit Tabs")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .environment(\.editMode, .constant(.active))
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if bar != settings.shownTabBar { settings.tabBar = bar }
                        dismiss()
                    }
                }
            }
        }
    }

    private var preview: some View {
        HStack(spacing: 0) {
            ForEach(bar) { previewTab($0.title, icon: $0.icon) }
            previewTab("More", icon: "ellipsis")
        }
        .padding(.vertical, Theme.Spacing.s)
        .padding(.horizontal, Theme.Spacing.s)
        .background(Color.appSecondaryBackground, in: .capsule)
        .dynamicTypeSize(.large)
        .accessibilityHidden(true)
    }

    private func previewTab(_ title: String, icon: String) -> some View {
        VStack(spacing: Theme.Spacing.xs) {
            Image(systemName: icon).font(.title3).frame(height: 24)
            Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .transition(.scale.combined(with: .opacity))
    }

    private enum RowAction { case add, remove }

    private func row(_ area: AppArea, action: RowAction?) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Button {
                withAnimation {
                    if action == .remove { bar.removeAll { $0 == area } } else { bar.append(area) }
                }
            } label: {
                Image(systemName: action == .add ? "plus.circle.fill" : "minus.circle.fill")
                    .font(.title3)
                    .foregroundStyle(action == .add ? Theme.Palette.success : Theme.Palette.danger)
            }
            .buttonStyle(.plain)
            .disabled(action == .add && isFull)
            .accessibilityLabel("\(action == .add ? "Add" : "Remove") \(area.title)")
            // A tab that always stays keeps the column, so the icons line up.
            .opacity(action == nil ? 0 : 1)
            .accessibilityHidden(action == nil)
            .allowsHitTesting(action != nil)
            Label { Text(area.title) } icon: { Image(systemName: area.icon).foregroundStyle(.tint) }
        }
    }
}
