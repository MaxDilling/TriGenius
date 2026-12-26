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
    enum RootTab: Hashable { case area(AppArea), more }

    /// Entry points select the area they mean; `RootTabView` shows it under More when it
    /// has no tab of its own.
    var selectedTab: RootTab = .area(.dashboard)
    /// The area pushed on the More page.
    var moreArea: AppArea?
    struct Prompt: Equatable {
        let text: String
        /// Sent on arrival rather than left in the input field.
        let sends: Bool
    }
    /// The prompt on its way to the chat, awaiting consumption by the chat view.
    var pendingPrompt: Prompt?
    /// The workout the calendar shows on top of its list; nil once popped.
    var openedWorkoutID: String?
    /// The filter the calendar's list is to open with; nil once taken over.
    var listFilter: ActivityFilter?
    /// Counts the taps on the calendar's tab while it is selected: back to today.
    var calendarReselections = 0
    /// The workout whose feedback sheet is up — the post-workout question in the foreground.
    var feedbackWorkoutID: String?
    /// What an update brought and the athlete has not seen; the dashboard decides when.
    var news: WhatsNew.News?
    /// The same while its sheet is up.
    var openedNews: WhatsNew.News?
    /// The improvements being celebrated over the whole app; empty when none are.
    var celebration: [MarkerMilestone] = []
    /// The improvement whose marker page the dashboard shows.
    var openedMilestone: MarkerMilestone?

    /// Switch to the Coach tab and pre-fill (but do not send) the given prompt.
    func openChat(prefill: String) {
        pendingPrompt = Prompt(text: prefill, sends: false)
        selectedTab = .area(.coach)
    }

    /// Switch to the Coach tab and ask the question right away.
    func ask(_ question: String) {
        pendingPrompt = Prompt(text: question, sends: true)
        selectedTab = .area(.coach)
    }

    /// Switch to the calendar's list, showing what `filter` matches.
    func openWorkoutList(_ filter: ActivityFilter) {
        openedWorkoutID = nil
        listFilter = filter
        selectedTab = .area(.calendar)
    }

    /// Switch to the calendar's list and push the given workout's page.
    func openWorkout(id: String) {
        openedWorkoutID = id
        selectedTab = .area(.calendar)
    }
}
