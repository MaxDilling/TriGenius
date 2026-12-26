import SwiftUI

/// One sport's page of the notebook. Its limits and injuries stand with the others on the
/// notebook itself; a strength athlete's place and experience on the strength profile.
struct SportNotesView: View {
    @ObservedObject var memory: CoachMemory
    let family: SportFamily

    private var sport: SportProgress { memory.sportProgress.progress(for: family.coachName) }

    var body: some View {
        List {
            Section {
                if family == .strength {
                    NavigationLink {
                        StrengthProfileView(memory: memory)
                    } label: {
                        LabeledContent("Strength Profile", value: sport.strengthProfile.place?.label ?? "Set up")
                    }
                } else {
                    StoredChoicePicker(title: "Level", none: "Not set",
                                       options: StrengthProfile.Experience.allCases.map(\.rawValue), stored: sport.currentLevel,
                                       known: { StrengthProfile.Experience(rawValue: $0.lowercased())?.rawValue }) { level in
                        update { $0.currentLevel = level }
                    }
                }
            }
            Section("Focus") {
                NoteField("What are you working on right now?", text: sport.currentFocus) { focus in
                    update { $0.currentFocus = focus }
                }
            }
            if family != .strength || sport.maxContinuous != nil {
                Section("Longest without a break") {
                    NoteField(longestPrompt, text: sport.maxContinuous) { longest in
                        update { $0.maxContinuous = longest }
                    }
                }
            }
            Section("What you can do") {
                NoteList(entries: sport.abilities, add: sport.abilities.isEmpty ? abilityPrompt : "Add an ability") { old, new in
                    update { $0.abilities.replaceEntry(old, with: new) }
                }
            }
            Section("Equipment") {
                NoteList(entries: sport.equipment, add: sport.equipment.isEmpty ? equipmentPrompt : "Add equipment") { old, new in
                    update { $0.equipment.replaceEntry(old, with: new) }
                }
            }
            Section("Notes") {
                NoteField("Anything else your coach should know?", text: sport.notes) { notes in
                    update { $0.notes = notes }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(family.displayName)
    }

    private func update(_ change: (inout SportProgress) -> Void) {
        memory.updateSportProgress(sport: family.coachName, change)
    }

    private var longestPrompt: String {
        switch family {
        case .swim: "e.g. 800 m freestyle"
        case .bike: "e.g. 3 hours"
        default: "e.g. 12 km"
        }
    }

    private var abilityPrompt: String {
        switch family {
        case .swim: "e.g. Flip turns, breathing to both sides"
        case .bike: "e.g. Riding in a group"
        case .run: "e.g. Running 5 km without a walk"
        default: "e.g. Five pull-ups"
        }
    }

    private var equipmentPrompt: String {
        switch family {
        case .swim: "e.g. Pull buoy, 25 m pool"
        case .bike: "e.g. Road bike with power meter"
        case .run: "e.g. Treadmill"
        default: "e.g. Two 16 kg kettlebells"
        }
    }
}
