import SwiftData
import SwiftUI

// MARK: - More
//
// The phone tab bar's last tab: every area of the app one tap away, whether or not it
// has a tab. An area in the tab bar opens there, so no screen exists twice.

struct MoreView<Destination: View>: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var memory: CoachMemory
    @Bindable var router: CoachRouter
    @ViewBuilder let destination: (AppArea) -> Destination

    @Query private var templates: [WorkoutTemplate]
    @State private var period: ATPPeriod?
    @State private var showsEditor = false
    @State private var showsLibrary = false

    var body: some View {
        // Read here: a change read only inside the list's lazy rows doesn't redraw them.
        let planValue = period?.label ?? "Set up"
        List {
            ForEach(AppArea.moreGroups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.areas) { row($0, value: $0 == .seasonPlan ? planValue : value($0)) }
                }
            }
        }
        .safeAreaBar(edge: .top) {
            ScreenHeader("More") {
                Button { showsEditor = true } label: {
                    Text("Edit Tabs").font(.subheadline.weight(.semibold)).headerSegment()
                }
                .buttonStyle(.plain)
                .headerPill()
            }
            .padding(.horizontal)
            .padding(.vertical, Theme.Spacing.s)
        }
        .background(Color.appBackground)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(item: $router.moreArea, destination: destination)
        .sheet(isPresented: $showsEditor) { TabBarEditorView(settings: settings) }
        .sheet(isPresented: $showsLibrary) { TemplateLibraryView(date: .now, isPresented: $showsLibrary) }
        .onAppear { loadPeriod() }
        .onReceive(NotificationCenter.default.publisher(for: .trainingDataDidChange)) { _ in loadPeriod() }
    }

    private func row(_ area: AppArea, value: String?) -> some View {
        Button { open(area) } label: {
            HStack {
                LabeledContent {
                    Text(value ?? "")
                } label: {
                    Label { Text(area.title) } icon: {
                        Image(systemName: area.icon).foregroundStyle(Color.accentColor)
                    }
                }
                Chevron()
            }
            .contentShape(.rect)
        }
        .tint(.primary)
    }

    private func open(_ area: AppArea) {
        if settings.tabBar.contains(area) {
            router.selectedTab = .area(area)
        } else if area == .library {
            showsLibrary = true
        } else {
            router.moreArea = area
        }
    }

    private func value(_ area: AppArea) -> String? {
        switch area {
        case .library: templates.isEmpty ? nil : "\(templates.count)"
        case .strengthProfile:
            memory.sportProgress.progress(for: "strength").strengthProfile.place?.label ?? "Set up"
        default: nil
        }
    }

    private func loadPeriod() { period = TrainingDataStore.shared.seasonLayout().current()?.period }
}
