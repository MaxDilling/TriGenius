import SwiftUI

// MARK: - Coach Router
//
// App-level navigation hub shared via the SwiftUI environment. Decouples "some
// surface wants to start a chat with text X" from the chat/tab views, so every entry
// point funnels through the router instead of reaching into the chat view directly:
// `ask(_:)` where the tap itself is the question, `openChat(prefill:)` everywhere else
// (a tapped notification, the dashboard insight), whose text the athlete sends.
//
// `pendingPrompt` is a one-shot: `CoachChatView` consumes and clears it, so switching
// tabs again never re-injects a stale prompt.

@MainActor
@Observable
final class CoachRouter {
    enum RootTab: Hashable { case dashboard, coach, calendar, activities }

    var selectedTab: RootTab = .dashboard
    struct Prompt: Equatable {
        let text: String
        /// Sent on arrival rather than left in the input field.
        let sends: Bool
    }
    /// The prompt on its way to the chat, awaiting consumption by the chat view.
    var pendingPrompt: Prompt?
    /// The workout the Activities tab shows on top of its list; nil once popped.
    var openedWorkoutID: String?
    /// The workout whose feedback sheet is up — the post-workout question in the foreground.
    var feedbackWorkoutID: String?

    /// Switch to the Coach tab and pre-fill (but do not send) the given prompt.
    func openChat(prefill: String) {
        pendingPrompt = Prompt(text: prefill, sends: false)
        selectedTab = .coach
    }

    /// Switch to the Coach tab and ask the question right away.
    func ask(_ question: String) {
        pendingPrompt = Prompt(text: question, sends: true)
        selectedTab = .coach
    }

    /// Switch to the Activities tab and push the given workout's page.
    func openWorkout(id: String) {
        openedWorkoutID = id
        selectedTab = .activities
    }
}
