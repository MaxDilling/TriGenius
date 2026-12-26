import SwiftUI

/// The feedback the coach noted from the chat, newest first, by whether it still reads it.
struct FeedbackNotesView: View {
    @ObservedObject var memory: CoachMemory

    private var read: [FeedbackEntry] { memory.recentFeedback.reversed() }

    var body: some View {
        let read = read
        let older = memory.feedbackHistory.reversed().filter { entry in !read.contains { $0.id == entry.id } }
        List {
            if !read.isEmpty {
                Section { rows(read) } header: { Text("Your coach reads these") } footer: {
                    Text("The newest ten of the last \(CoachMemory.feedbackWindowWeeks) weeks. Something that should last belongs in the notebook as a limit or a preference.")
                }
            }
            if !older.isEmpty {
                Section("Older, no longer read by your coach") { rows(older) }
            }
        }
        .overlay {
            if memory.feedbackHistory.isEmpty {
                ContentUnavailableView("No feedback yet", systemImage: "bubble.left.and.text.bubble.right",
                                       description: Text("Tell your coach how training feels, and it notes it here."))
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle("Your Feedback")
    }

    private func rows(_ entries: [FeedbackEntry]) -> some View {
        ForEach(entries) { entry in
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Text(entry.date.formatted(date: .abbreviated, time: .omitted))
                    Spacer()
                    Menu(entry.category.capitalized) {
                        ForEach(FeedbackEntry.categories, id: \.self) { category in
                            Button(category.capitalized) { save(entry) { $0.category = category } }
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                NoteField("", text: entry.feedback) { text in
                    guard let text else { return memory.updateFeedback(id: entry.id, to: nil) }
                    save(entry) { $0.feedback = text }
                }
                .font(.subheadline)
            }
            .swipeActions {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    withAnimation { memory.updateFeedback(id: entry.id, to: nil) }
                }
            }
        }
    }

    private func save(_ entry: FeedbackEntry, _ change: (inout FeedbackEntry) -> Void) {
        var changed = memory.feedbackHistory.first { $0.id == entry.id } ?? entry
        change(&changed)
        memory.updateFeedback(id: entry.id, to: changed)
    }
}
