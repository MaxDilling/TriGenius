import SwiftUI

// MARK: - Settings View

/// The settings hub: each row names a sub-page and shows that page's current state,
/// so little is configured on the root itself.
struct SettingsView: View {
    let brain: CoachBrain
    @ObservedObject var settings: AppSettings
    @ObservedObject var memory: CoachMemory
    let onBackendChanged: () -> Void

    @ObservedObject private var reminders = ReminderStore.shared
    @State private var garminConnected = true
    @State private var calendarAccess = CalendarService.shared.accessState
    @State private var showsTabBarEditor = false
    @Environment(\.hasMoreTab) private var hasMoreTab

    var body: some View {
        List {
            Section("Connect") {
                row("Connections", icon: "arrow.triangle.2.circlepath",
                    value: garminMissing ? "Garmin not connected"
                        : settings.readSources.map(\.displayName).sorted().joined(separator: " · "),
                    warning: garminMissing) {
                    ConnectionsView(settings: settings, onBackendChanged: onBackendChanged)
                }
                row("Calendar Access", icon: "calendar", value: calendarValue, warning: calendarAccess == .denied) {
                    CalendarSettingsView()
                }
            }

            Section("Athlete") {
                row("Coach's Notebook", icon: "book.closed", value: memory.userProfile.name) {
                    CoachNotebookView(memory: memory, settings: settings)
                }
                row("Thresholds & Zones", icon: "gauge.with.dots.needle.67percent") {
                    PerformanceSettingsView(settings: settings)
                }
                row("Sports & Targets", icon: "chart.pie", value: sportsValue) {
                    WeeklyTargetsView(memory: memory, settings: settings)
                }
                row("Strength Profile", icon: "dumbbell",
                    value: memory.sportProgress.progress(for: "strength").strengthProfile.place?.label ?? "Set up") {
                    StrengthProfileView(memory: memory)
                }
            }

            Section {
                row("AI Model", icon: "sparkles", value: aiModelIssue ?? settings.selectedBackend.displayName,
                    warning: aiModelIssue != nil) {
                    AIModelSettingsView(settings: settings, onBackendChanged: onBackendChanged)
                }
                row("Notifications", icon: "bell.badge", value: notificationsValue) {
                    NotificationSettingsView(settings: settings)
                }
                Toggle(isOn: $settings.fillsFreeDays) {
                    Label("Fill free days", systemImage: "calendar.badge.plus")
                }
            } header: {
                Text("Coach")
            } footer: {
                Text(settings.fillsFreeDays
                     ? "At the first launch of a day your coach plans the free days of the next 7 days. It never changes, moves or deletes a session. This sends your training data to your AI model, at most two requests a day."
                     : "Your coach asks before it plans your free days: the dashboard offers it under Up Next.")
            }

            Section {
                row("Dashboard Layout", icon: "rectangle.grid.1x2") {
                    DashboardLayoutView(settings: settings)
                }
                if hasMoreTab {
                    Button { showsTabBarEditor = true } label: {
                        HStack {
                            Label { Text("Tab Bar") } icon: {
                                Image(systemName: "dock.rectangle").foregroundStyle(Color.accentColor)
                            }
                            Spacer()
                            Chevron()
                        }
                        .contentShape(.rect)
                    }
                    .tint(.primary)
                }
                Toggle(isOn: $settings.gamification) {
                    Label("Gamification", systemImage: "flame")
                }
            } header: {
                Text("App")
            } footer: {
                Text("Gamification counts your weeks on plan in a row, with a squirrel on the dashboard. Rest days and breaks never cost you anything.")
            }

            Section {
                row("Privacy & Data", icon: "hand.raised") {
                    PrivacyDataView(brain: brain, settings: settings, memory: memory, onBackendChanged: onBackendChanged)
                }
                row("Developer", icon: "hammer") {
                    DeveloperView(brain: brain, settings: settings, memory: memory)
                }
            } footer: {
                Text("TriGenius \(Self.appVersion)")
            }
        }
        .navigationTitle("Settings")
        .sheet(isPresented: $showsTabBarEditor) { TabBarEditorView(settings: settings) }
        .task {
            calendarAccess = CalendarService.shared.accessState
            garminConnected = await GarminAuth.shared.isAuthenticated
        }
        .onReceive(NotificationCenter.default.publisher(for: .garminAuthDidChange)) { _ in
            Task { garminConnected = await GarminAuth.shared.isAuthenticated }
        }
    }

    private func row<Destination: View>(_ title: String, icon: String, value: String? = nil, warning: Bool = false,
                                        @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink(destination: destination) {
            LabeledContent {
                Text(value ?? "").foregroundStyle(warning ? Theme.Palette.warning : Color.secondary)
            } label: {
                Label(title, systemImage: icon)
            }
        }
    }

    // MARK: - Row values

    private var garminMissing: Bool {
        !garminConnected && (settings.readSources.contains(.garmin) || settings.writeTarget == .garmin)
    }

    private var calendarValue: String {
        switch calendarAccess {
        case .authorized: "On"
        case .notDetermined: "Not set up"
        case .denied: "Access denied"
        }
    }

    private var sportsValue: String {
        let sports = SportFamily.selectable.filter(memory.weeklyStructure.trains)
        return sports == SportFamily.selectable ? "All sports" : sports.map(\.displayName).joined(separator: ", ")
    }

    /// What still keeps the selected backend from answering, if anything.
    private var aiModelIssue: String? {
        switch settings.selectedBackend {
        case .openRouter where settings.needsCloudConsent: "Consent required"
        case .openRouter where settings.openRouterAPIKey.isEmpty: "API key required"
        case .lmStudio where settings.lmStudioBaseURL.isEmpty: "Server URL required"
        default: nil
        }
    }

    private var notificationsValue: String {
        let count = reminders.rules.filter(\.enabled).count
        if count == 0 { return settings.proactiveNotifications ? "Form alerts" : "Off" }
        return count == 1 ? "1 reminder" : "\(count) reminders"
    }

    /// Marketing version + build, e.g. "0.0.3 (13)".
    static var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }
}
