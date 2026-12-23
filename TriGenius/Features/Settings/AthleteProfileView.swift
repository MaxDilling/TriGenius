import SwiftUI

// MARK: - Athlete Profile

/// What the coach knows the athlete by. Read-only: the coach keeps it from the chat.
struct AthleteProfileView: View {
    @ObservedObject var memory: CoachMemory
    @State private var showResetConfirm = false

    var body: some View {
        List {
            Section {
                LabeledContent("Name", value: memory.userProfile.name ?? "—")
                if !memory.userProfile.goals.isEmpty {
                    LabeledContent("Goals", value: memory.userProfile.goals.joined(separator: ", "))
                }
            } footer: {
                Text("Your coach fills this in from your conversations — tell it when something changes.")
            }

            Section {
                Button(role: .destructive) {
                    showResetConfirm = true
                } label: {
                    Label("Reset profile", systemImage: "trash")
                }
                .alert("Delete athlete profile?", isPresented: $showResetConfirm) {
                    Button("Delete", role: .destructive) {
                        memory.updateProfile { $0 = UserProfile() }
                        memory.updateWeeklyStructure { $0 = WeeklyStructure() }
                        memory.updatePreferences { $0 = AthletePreferences() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Deletes your profile, weekly structure and preferences. Your workouts are kept.")
                }
            }
        }
        .navigationTitle("Profile")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
