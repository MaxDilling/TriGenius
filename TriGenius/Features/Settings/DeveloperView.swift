import SwiftUI

/// Settings sub-page for what an athlete never needs: a look at what the coach is told and
/// does, and the maintenance of stored values.
struct DeveloperView: View {
    let brain: CoachBrain
    @ObservedObject var settings: AppSettings
    @ObservedObject var memory: CoachMemory

    @State private var plannedTSSRecomputeCount: Int?
    #if DEBUG
    @State private var showClearDBConfirm = false
    @State private var showDeletePerfConfirm = false
    @State private var showDeleteMaxHRConfirm = false
    #endif

    var body: some View {
        List {
            Section {
                Toggle(isOn: $settings.debugMode) {
                    Label("Debug mode", systemImage: "ladybug")
                }
            } footer: {
                Text("Shows the coach's hidden tool calls in the chat, logs the full prompt to the console, and adds a JSON export to every workout's menu.")
            }

            Section {
                Toggle(isOn: $settings.showsTissueLoad) {
                    Label("Tissue Load", systemImage: AppArea.tissueLoad.icon)
                }
                .onChange(of: settings.showsTissueLoad) { brain.refreshTools() }
            } footer: {
                Text("Forecasts when each muscle and tendon is clear for hard work again. The model isn't calibrated yet, so this is off by default. On, it has its own screen and dashboard section, and the hints, the coach and the plans for free days use it.")
            }

            Section("Inspect & Test") {
                NavigationLink {
                    ReminderTestView()
                } label: {
                    Label("Test Reminders", systemImage: "bell.badge.waveform")
                }
                #if DEBUG
                NavigationLink {
                    ExerciseGalleryView()
                } label: {
                    Label("Exercise Animations", systemImage: "figure.strengthtraining.traditional")
                }
                #endif
                NavigationLink {
                    ToolDebugView(brain: brain)
                } label: {
                    Label("Tool Runner", systemImage: "wrench.and.screwdriver")
                }
                NavigationLink {
                    PromptDebugView(title: "System Prompt",
                                    explanation: "The fully rendered system prompt for the current state, exactly as sent to the backend. Regenerated each time you open or refresh.") {
                        brain.debugSystemPrompt
                    }
                } label: {
                    Label("System Prompt", systemImage: "text.alignleft")
                }
                NavigationLink {
                    PromptDebugView(title: "Dashboard Insight",
                                    explanation: "The full prompt that generates the one-line insight under the weekly rings on the Dashboard — system prompt plus the live training-state summary sent as the user message. Rebuilt each time you open or refresh.") {
                        DashboardViewModel.debugInsightPrompt(context: DashboardContext(
                            readSources: settings.readSources,
                            weeklyStructure: memory.weeklyStructure,
                            makeBackend: settings.makeSummaryBackend,
                            aiInsightEnabled: settings.isVisible(.aiInsight),
                            trendsEnabled: false,
                            thisWeekEnabled: false
                        ))
                    }
                } label: {
                    Label("Dashboard Insight Prompt", systemImage: "sparkles")
                }
                NavigationLink {
                    MemoryDebugView(memory: memory)
                } label: {
                    Label("Storage (coach_memory.json)", systemImage: "curlybraces")
                }
                NavigationLink {
                    ReportsDebugView()
                } label: {
                    Label("Reports", systemImage: "exclamationmark.bubble")
                }
            }

            Section("Recompute") {
                HistoryRecompute(isStale: false)
                Button {
                    plannedTSSRecomputeCount = TrainingDataStore.shared.recomputePlannedTSS()
                } label: {
                    Label("Recompute planned TSS", systemImage: "arrow.triangle.2.circlepath")
                }
                .alert(
                    "Planned TSS recomputed",
                    isPresented: Binding(
                        get: { plannedTSSRecomputeCount != nil },
                        set: { if !$0 { plannedTSSRecomputeCount = nil } }
                    )
                ) {
                    Button("OK") { plannedTSSRecomputeCount = nil }
                } message: {
                    Text("\(plannedTSSRecomputeCount ?? 0) workout(s) updated against the current thresholds.")
                }
            }

            #if DEBUG
            Section("Delete Stored Values") {
                Button(role: .destructive) {
                    showClearDBConfirm = true
                } label: {
                    Label("Clear local database", systemImage: "externaldrive.badge.xmark")
                }
                .alert("Clear local database?", isPresented: $showClearDBConfirm) {
                    Button("Clear", role: .destructive) {
                        TrainingDataStore.shared.deleteAllData()
                        DataSyncCoordinator.shared.resetSyncState()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Deletes all synced workouts, performance metrics and scheduled workouts from the local database and resets the sync state. Your profile and settings are kept; data re-syncs on next launch.")
                }
                Button(role: .destructive) {
                    showDeletePerfConfirm = true
                } label: {
                    Label("Delete historical performance data", systemImage: "chart.line.downtrend.xyaxis")
                }
                .alert("Delete historical performance data?", isPresented: $showDeletePerfConfirm) {
                    Button("Delete", role: .destructive) {
                        TrainingDataStore.shared.deletePerformanceMetrics()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Removes the stored performance history (FTP, VO₂max, thresholds, zones, weight). Daily wellness (sleep, resting HR, HRV) and your activities are kept; values re-sync from Garmin on the next sync or backfill.")
                }
                Button(role: .destructive) {
                    showDeleteMaxHRConfirm = true
                } label: {
                    Label("Delete max HR history", systemImage: "heart.slash")
                }
                .alert("Delete max HR history?", isPresented: $showDeleteMaxHRConfirm) {
                    Button("Delete", role: .destructive) {
                        TrainingDataStore.shared.deleteMetricSeries("max_hr")
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Removes every stored max-HR reading. Garmin sends max HR as a current setting with no date of its own, so a wrong value stays on the days it was synced and no resync rewrites it — clearing lets the next sync, or your own entry, stand alone. LTHR and threshold pace both depend on it.")
                }
            }
            #endif
        }
        .navigationTitle("Developer")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
