import SwiftUI

/// The workout page's toolbar: its menu — linking, renaming, planning again, deleting —
/// with the alerts and sheets those lead to, and the map style beside it.
struct WorkoutActions: ViewModifier {
    let record: WorkoutRecord
    let showsMapStyle: Bool
    /// Also set by the TSS figure on the page.
    @Binding var editingTSS: Bool

    @State private var exportFile: ExportFile?
    @State private var actionError: String?
    @State private var templateSave: [String]?
    @State private var planAgain: WorkoutEditorContext?
    @State private var showDistanceEdit = false
    @State private var distanceInput = ""
    @State private var tssInput = ""
    @State private var showRenameEdit = false
    @State private var nameInput = ""
    @State private var showDeleteConfirm = false
    @State private var showUnlinkConfirm = false
    @State private var showIgnoreConfirm = false
    @Environment(\.dismiss) private var dismiss

    /// Open plans this standalone completed activity could be linked to, nearest
    /// planned day first. Empty unless the row is a standalone completed activity.
    private var linkCandidates: [WorkoutRecord] {
        guard record.isCompleted, !record.isPlanned else { return [] }
        return TrainingDataStore.shared.openPlansMatching(activity: record)
    }

    private func planMenuLabel(_ plan: WorkoutRecord) -> String {
        let day = plan.date.formatted(.dateTime.day().month())
        guard plan.targetDurationMinutes > 0 else { return "\(plan.name) · \(day)" }
        return "\(plan.name) · \(Int(plan.targetDurationMinutes)) min · \(day)"
    }

    /// The Developer "Debug Mode" toggle, read live from `UserDefaults` (the same
    /// `debug_mode` key `AppSettings` persists) — gates the JSON export button.
    private var debugModeEnabled: Bool {
        UserDefaults.standard.bool(forKey: "debug_mode")
    }

    private func export() {
        Task {
            do {
                exportFile = ExportFile(urls: [try await WorkoutDebugExport.file(for: record)])
            } catch {
                actionError = error.localizedDescription
            }
        }
    }

    private var enteredTSS: Double? {
        Double(tssInput.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
            .flatMap { TrainingDataStore.enteredTSSRange.contains($0) ? $0 : nil }
    }

    func body(content: Content) -> some View {
        content
        .toolbar {
            // Declared here, not by the map page, so it sits left of the menu.
            if showsMapStyle {
                ToolbarItem(placement: .primaryAction) { RouteMapStyleButton() }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if record.isPlanned, record.isCompleted {
                        Button { showUnlinkConfirm = true } label: {
                            Label("Unlink actual", systemImage: "personalhotspot.slash")
                        }
                    }
                    if !linkCandidates.isEmpty {
                        Menu {
                            ForEach(linkCandidates, id: \.id) { plan in
                                Button {
                                    TrainingDataStore.shared.linkActual(activityId: record.id, toPlanId: plan.id)
                                    dismiss()
                                } label: {
                                    Text(planMenuLabel(plan))
                                }
                            }
                        } label: {
                            Label("Link to planned workout", systemImage: "link.badge.plus")
                        }
                    }
                    Button {
                        nameInput = record.name
                        showRenameEdit = true
                    } label: {
                        Label("Rename", systemImage: "pencil.line")
                    }
                    if let seed = PlanSeed(record) {
                        Button("Plan Again", systemImage: "calendar.badge.plus") {
                            let weekday = DateComponents(weekday: Calendar.current.component(.weekday, from: record.date))
                            let next = Calendar.current.nextDate(after: .now, matching: weekday, matchingPolicy: .nextTime)
                            planAgain = .create(seed, date: next ?? .now)
                        }
                        Button("Save as Template", systemImage: "square.stack") {
                            templateSave = TrainingDataStore.shared.saveTemplate(seed.workoutData)
                        }
                    }
                    if record.family != .strength, record.segmentsJSON.isEmpty {
                        Button {
                            distanceInput = String(format: "%.2f", record.distanceKm)
                            showDistanceEdit = true
                        } label: {
                            Label("Edit distance", systemImage: "pencil")
                        }
                    }
                    if record.isCompleted, record.recordedSets.isEmpty {
                        Button("Edit TSS", systemImage: "gauge.with.needle") { editingTSS = true }
                    }
                    if debugModeEnabled {
                        Button(action: export) {
                            Label("Export workout (JSON)", systemImage: "ladybug")
                        }
                        if record.completedActivityId.hasPrefix("garmin:") || record.completedActivityId.hasPrefix("healthkit:") {
                            Button {
                                Task {
                                    let ok = await DataSyncCoordinator.shared.refetchActivity(
                                        id: record.completedActivityId, date: record.date)
                                    if !ok { actionError = "Refetch failed — source unavailable." }
                                }
                            } label: {
                                Label("Refetch from source", systemImage: "arrow.clockwise")
                            }
                        }
                        Button {
                            TrainingDataStore.shared.rescoreActivity(id: record.id)
                        } label: {
                            Label("Recalculate TSS", systemImage: "function")
                        }
                    }
                    if record.isCompleted, !record.isPlanned {
                        Button(role: .destructive) {
                            showIgnoreConfirm = true
                        } label: {
                            Label("Ignore workout", systemImage: "eye.slash")
                        }
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Delete workout", systemImage: "trash")
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .alert("Delete this workout?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                TrainingDataStore.shared.deleteActivity(id: record.id)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the stored row. A full re-sync of its source re-creates it — use this to verify the sync rebuilds the record.")
        }
        .alert("Unlink this activity from its plan?", isPresented: $showUnlinkConfirm) {
            Button("Unlink", role: .destructive) {
                TrainingDataStore.shared.unlinkActual(planId: record.id)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Splits this row into the open plan and a standalone activity, so you can link the correct activity to the plan.")
        }
        .alert("Ignore this workout?", isPresented: $showIgnoreConfirm) {
            Button("Ignore", role: .destructive) {
                TrainingDataStore.shared.ignoreActivity(id: record.id)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes this workout and stops it from re-syncing — for a duplicate recorded on another device. Restore it anytime from Settings → Connections → Ignored workouts.")
        }
        .sheet(item: $exportFile) { file in ShareSheet(items: file.urls) }
        .templateSaveAlert($templateSave)
        .sheet(item: $planAgain) { WorkoutEditorSheet(context: $0) }
        .alert("Action failed", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .alert("Rename workout", isPresented: $showRenameEdit) {
            TextField("Name", text: $nameInput)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let trimmed = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    TrainingDataStore.shared.renameActivity(id: record.id, name: trimmed)
                }
            }
        } message: {
            Text("Overrides the workout's name; survives the next sync.")
        }
        .alert("Override distance", isPresented: $showDistanceEdit) {
            TextField("Distance (km)", text: $distanceInput)
                #if os(iOS)
                .keyboardType(.decimalPad)
                #endif
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let cleaned = distanceInput.replacingOccurrences(of: ",", with: ".")
                if let km = Double(cleaned), km >= 0 {
                    TrainingDataStore.shared.overrideDistance(activityId: record.id, distanceKm: km)
                }
            }
        } message: {
            Text("Manually set this activity's distance. Recomputes its TSS; survives the next Garmin sync.")
        }
        .onChange(of: editingTSS) { _, editing in
            if editing { tssInput = record.tss.map { "\(Int($0.rounded()))" } ?? "" }
        }
        .alert("Edit TSS", isPresented: $editingTSS) {
            TextField("TSS", text: $tssInput)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            Button("Save") {
                TrainingDataStore.shared.overrideTSS(activityId: record.id, tss: enteredTSS)
            }
            .disabled(enteredTSS == nil)
            if record.hasEnteredTSS {
                Button("Use Calculated TSS") {
                    TrainingDataStore.shared.overrideTSS(activityId: record.id, tss: nil)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(record.segmentsJSON.isEmpty
                 ? "Your number counts everywhere in place of the calculated TSS, also after the next sync."
                 : "Your number for the whole session, split over its legs like the calculated TSS. It counts everywhere, also after the next sync.")
        }
    }
}
