import MapKit
import SwiftUI

// MARK: - Coach's Notebook
//
// Settings → Coach's Notebook: everything `CoachMemory` holds, changed in place. Every
// write names the entry it changes and goes through `CoachMemory`, which edits the section
// as stored — so what the coach or another device writes while the page is open stays.
// The sport split and the strength profile keep their own pages, linked from here.

struct CoachNotebookView: View {
    @ObservedObject var memory: CoachMemory
    @ObservedObject var settings: AppSettings

    @State private var limitDraft: LimitDraft?
    @State private var showClearConfirm = false

    private var week: WeeklyStructure { memory.weeklyStructure }

    var body: some View {
        List {
            aboutSection
            goalsSection
            limitsSection
            preferencesSection
            weekSection
            sportsSection
            moreSection
            clearSection
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle("Coach's Notebook")
        .sheet(item: $limitDraft) { LimitEditorSheet(memory: memory, draft: $0) }
    }

    // MARK: The athlete

    private var aboutSection: some View {
        Section {
            LabeledContent("Name") {
                NoteField("What should your coach call you?", text: memory.userProfile.name) { name in
                    memory.updateProfile { $0.name = name }
                }
                .multilineTextAlignment(.trailing)
            }
        } header: {
            Text("What your coach remembers about you. It takes notes while you chat, and you can change every one of them.")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
                .textCase(nil)
                .padding(.bottom, Theme.Spacing.s)
        }
    }

    private var goalsSection: some View {
        Section("Goals") {
            NoteList(entries: memory.userProfile.goals,
                     add: memory.userProfile.goals.isEmpty ? "What are you training for?" : "Add a goal") { old, new in
                memory.updateProfile { $0.goals.replaceEntry(old, with: new) }
            }
            VStack(alignment: .leading, spacing: 2) {
                if memory.userProfile.motivation != nil {
                    Text("Why").font(.caption).foregroundStyle(.secondary)
                }
                NoteField("Why does it matter to you?", text: memory.userProfile.motivation) { why in
                    memory.updateProfile { $0.motivation = why }
                }
            }
        }
    }

    // MARK: What binds, what counts

    private var limitsSection: some View {
        Section {
            ForEach(memory.hardLimits) { limit in
                Button { limitDraft = LimitDraft(limit) } label: { LimitRow(limit: limit) }
                    .tint(.primary)
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            withAnimation { memory.replaceLimit(limit, with: nil) }
                        }
                    }
            }
            if week.trains(.strength) || !strength.excludedAreas.isEmpty {
                NavigationLink {
                    StrengthProfileView(memory: memory)
                } label: {
                    LabeledContent("Areas to work around") {
                        Text(strength.excludedAreas.isEmpty ? "None"
                             : StrengthProfile.Area.allCases.filter(strength.excludedAreas.contains).map(\.label).joined(separator: ", "))
                    }
                }
            }
            Button("Add a limit or injury", systemImage: "plus") { limitDraft = LimitDraft(sport: trainedSports.first ?? .run) }
        } header: {
            Label("Your coach must respect", systemImage: "exclamationmark.shield.fill")
                .foregroundStyle(Theme.Palette.danger)
        } footer: {
            Text("Binding: your coach never plans against these. They stay until you remove them.")
        }
    }

    private var preferencesSection: some View {
        Section {
            NoteList(entries: memory.preferences.trainingPreferences,
                     add: memory.preferences.trainingPreferences.isEmpty ? "What do you like, what not?" : "Add a preference") { old, new in
                memory.updatePreferences { $0.trainingPreferences.replaceEntry(old, with: new) }
            }
        } header: {
            Label("Your coach takes into account", systemImage: "heart.fill")
                .foregroundStyle(Theme.Palette.info)
        } footer: {
            Text("Your coach follows these by default, and may suggest something else.")
        }
    }

    // MARK: The week

    private var weekSection: some View {
        Section("Your week") {
            Picker("Most hours a week", selection: Binding(
                get: { week.maxHours },
                set: { hours in memory.updateWeeklyStructure { $0.maxHours = hours } }
            )) {
                Text("Not set").tag(Int?.none)
                ForEach(Set(2...30).union([week.maxHours].compactMap { $0 }).sorted(), id: \.self) { Text("\($0) h").tag(Optional($0)) }
            }
            dayPicker("Rest day", none: "Flexible", \.preferredRestDay)
            if week.trains(.run) || week.longRunDay != nil { dayPicker("Long run", none: "Any day", \.longRunDay) }
            if week.trains(.bike) || week.longRideDay != nil { dayPicker("Long ride", none: "Any day", \.longRideDay) }
            NavigationLink {
                WeeklyTargetsView(memory: memory, settings: settings)
            } label: {
                LabeledContent("Sports & Targets", value: split)
            }
            ForEach(SportFamily.triathlon.filter { week.sportFloors[$0] != nil }) { family in
                LabeledContent("\(family.displayName), at least", value: "\(Int(week.sportFloors[family] ?? 0)) TSS a week")
            }
            .onDelete { offsets in
                let floors = SportFamily.triathlon.filter { week.sportFloors[$0] != nil }
                memory.updateWeeklyStructure { week in offsets.forEach { week.sportFloors[floors[$0]] = nil } }
            }
        }
    }

    private func dayPicker(_ title: String, none: String, _ day: WritableKeyPath<WeeklyStructure, String?>) -> some View {
        StoredChoicePicker(title: title, none: none, options: Self.weekdays, stored: week[keyPath: day],
                           known: { WeekLayout.weekday(stored: $0).map { Self.englishWeek[$0 - 1] } }) { name in
            memory.updateWeeklyStructure { $0[keyPath: day] = name }
        }
    }

    /// Sunday first, as `Calendar` counts.
    private static let englishWeek: [String] = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en")
        return calendar.weekdaySymbols
    }()
    private static let weekdays = Array(englishWeek[1...] + englishWeek[..<1])

    private var split: String {
        let ratio = week.effectiveRatio
        guard ratio.count > 1 else { return trainedSports.map(\.displayName).joined(separator: ", ") }
        return SportFamily.triathlon.compactMap { family in
            ratio[family].map { "\(family.displayName) \($0.formatted(.percent.precision(.fractionLength(0))))" }
        }.joined(separator: " · ")
    }

    // MARK: The sports

    private var trainedSports: [SportFamily] { SportFamily.selectable.filter(week.trains) }

    private var strength: StrengthProfile { memory.sportProgress.progress(for: "strength").strengthProfile }

    /// A sport the athlete doesn't train shows only while something is noted about it.
    private var sportsSection: some View {
        Section("Your sports") {
            ForEach(SportFamily.selectable.filter { week.trains($0) || summary($0) != nil }) { family in
                NavigationLink {
                    SportNotesView(memory: memory, family: family)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(family.displayName)
                            Text(summary(family) ?? "Tell your coach where you stand")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    } icon: {
                        Image(systemName: family.icon).foregroundStyle(family.color)
                    }
                }
            }
        }
    }

    private func summary(_ family: SportFamily) -> String? {
        let sport = memory.sportProgress.progress(for: family.coachName)
        let parts = [sport.currentLevel, sport.strengthProfile.place?.label, sport.currentFocus, sport.maxContinuous]
            .compactMap { $0 } + sport.abilities + sport.equipment + [sport.notes].compactMap { $0 }
        guard let first = parts.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: " · ")
    }

    // MARK: The rest

    private var moreSection: some View {
        Section {
            NavigationLink {
                FeedbackNotesView(memory: memory)
            } label: {
                LabeledContent("Your feedback", value: "\(memory.feedbackHistory.count)")
            }
            if let place = memory.userProfile.coordinates {
                NavigationLink("Location") {
                    LocationNoteView(center: .init(latitude: place.lat, longitude: place.lon)) {
                        memory.updateProfile { $0.coordinates = nil }
                    }
                }
            }
        }
    }

    private var clearSection: some View {
        Section {
            Button("Clear Notebook", role: .destructive) { showClearConfirm = true }
                .alert("Clear the whole notebook?", isPresented: $showClearConfirm) {
                    Button("Clear", role: .destructive) { memory.reset() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Deletes everything on this page on all your devices: goals, limits and injuries, preferences, your week with its sports and targets, the strength profile and your feedback. Your workouts and season plan are kept.")
                }
        }
    }
}

// MARK: - Location

private struct LocationNoteView: View {
    let center: CLLocationCoordinate2D
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                Map(initialPosition: .region(MKCoordinateRegion(center: center, latitudinalMeters: 20_000, longitudinalMeters: 20_000)),
                    interactionModes: []) {
                    Marker("", coordinate: center)
                }
                .frame(height: 260)
                .listRowInsets(EdgeInsets())
                Button("Delete Location", role: .destructive) {
                    delete()
                    dismiss()
                }
            } footer: {
                Text("Stored with your profile. Neither your coach nor the app uses it.")
            }
        }
        .navigationTitle("Location")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
