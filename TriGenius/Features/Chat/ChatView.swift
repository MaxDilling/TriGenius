import SwiftUI
import Combine
#if os(iOS)
import UIKit
#endif

// MARK: - Chat Message Model

struct ChatMessage: Identifiable {
    /// `.thinking` rows (Debug Mode) carry the model's streamed reasoning trace.
    enum Author { case user, coach, tool, thinking }
    var id = UUID()
    let author: Author
    var text: String
    let timestamp: Date
    /// Set only for `.tool` messages (Debug Mode) — the underlying tool call.
    var toolEvent: CoachToolEvent? = nil
    /// Set for auto-emitted card rows (plan mutations) — rendered as a
    /// `ChatCardView` instead of a text bubble.
    var card: ChatCard? = nil
    /// The reply pulled in live web-search results — shows a globe badge whose
    /// popover lists these sources.
    var webCitations: [WebCitation] = []
    /// The athlete's vote on the reply this bubble closes.
    var rating: ReplyRating? = nil
    /// What the reply this bubble closes cost in US dollars, where the provider reported it.
    var cost: Double? = nil
    /// What the long-term coach said for the reply this bubble closes, if it was asked.
    var advice: LongTermAdvice? = nil

    var isUser: Bool { author == .user }
    /// The vote, while its rating still exists — ratings can be deleted in Settings.
    @MainActor var activeRating: ReplyRating? {
        rating.flatMap { ReplyRatingStore.shared.ids.contains($0.id) ? $0 : nil }
    }
}

// MARK: - Chat ViewModel

@MainActor
@Observable
final class ChatViewModel {
    var messages: [ChatMessage] = []
    var inputText = ""
    /// Dots visible: the coach is working and no text is currently streaming
    /// into a bubble. Cleared on each text chunk, raised again on every tool
    /// execution, so the long tool phases between text segments stay covered.
    var isThinking = false
    /// A send is in flight end-to-end — drives the stop button and input lock.
    var isResponding = false
    var showGreeting = true

    private let brain: CoachBrain
    private var seenResetCount: Int
    private var respondTask: Task<Void, Never>?

    /// The coach bubble currently being streamed into, if any. Reset to `nil`
    /// whenever a tool call is rendered, so text arriving *after* a tool call
    /// starts a fresh bubble *below* it — keeping tool calls and reply text in
    /// the chronological order they actually occurred.
    private var currentCoachID: UUID?

    /// The thinking row (Debug Mode) currently receiving reasoning deltas.
    /// Reset alongside `currentCoachID`, so each model turn gets its own row.
    private var currentThinkingID: UUID?

    /// Computed once at init — avoids re-running brain.greeting() (memory
    /// access + Calendar allocation) on every body re-evaluation / keystroke.
    let greeting: String
    private(set) var exampleQuestions: [String] = []

    init(brain: CoachBrain) {
        self.brain = brain
        self.seenResetCount = brain.resetCount
        self.greeting = brain.greeting()
        // Restore the persisted transcript (text + cards). The brain restored its
        // own LLM context in its init; here we rebuild the visible bubbles.
        self.messages = Self.restoredMessages()
        self.showGreeting = messages.isEmpty
    }

    /// Rebuild the chat bubbles from the persisted session — user/coach text and
    /// coach card rows (tool/thinking rows and citation badges aren't persisted).
    private static func restoredMessages() -> [ChatMessage] {
        ChatStore.shared.turns.map { saved in
            if let card = saved.card {
                return ChatMessage(author: .coach, text: "", timestamp: saved.timestamp, card: card)
            }
            return ChatMessage(author: saved.role == "user" ? .user : .coach,
                               text: saved.text, timestamp: saved.timestamp, rating: saved.rating, cost: saved.cost,
                               advice: saved.advice)
        }
    }

    /// Serialize the current transcript to the persisted session. Keeps user/coach
    /// text and card rows; drops Debug-Mode tool/thinking rows and the citation badge.
    private func persist() {
        let saved: [SavedTurn] = messages.compactMap { msg in
            switch msg.author {
            case .user:
                guard !msg.text.isEmpty else { return nil }
                return SavedTurn(role: "user", text: msg.text, timestamp: msg.timestamp)
            case .coach:
                if let card = msg.card {
                    return SavedTurn(role: "assistant", text: "", timestamp: msg.timestamp, card: card)
                }
                guard !msg.text.isEmpty else { return nil }
                return SavedTurn(role: "assistant", text: msg.text, timestamp: msg.timestamp, rating: msg.rating, cost: msg.cost,
                                 advice: msg.advice)
            case .tool, .thinking:
                return nil
            }
        }
        ChatStore.shared.save(saved)
    }

    /// Wire this view model up as the brain's tool-event observer. Called from
    /// the view's `onAppear` — NOT from `init` — so the handler always points at
    /// the live `@State` instance. SwiftUI re-evaluates `CoachChatView.init` (and
    /// thus constructs throwaway view models) on every parent re-render; doing
    /// this in `init` would let a discarded model hijack the single handler slot
    /// with a `[weak self]` that immediately deallocates, silently dropping tool
    /// bubbles. `attach()` is idempotent and self-healing on each appearance.
    func attach() {
        if seenResetCount != brain.resetCount { clearTranscript() }
        exampleQuestions = brain.exampleQuestions()
        brain.resetHandler = { [weak self] in self?.clearTranscript() }
        // Debug Mode: render the coach's hidden tool calls inline. The handler
        // only fires when Debug Mode is on (gated in CoachBrain).
        brain.toolEventHandler = { [weak self] event in
            guard let self else { return }
            self.messages.append(ChatMessage(
                author: .tool,
                text: event.name,
                timestamp: event.timestamp,
                toolEvent: event
            ))
            // Close the current coach segment: any reply text that streams in
            // after this tool call belongs in a new bubble *below* it.
            self.currentCoachID = nil
            self.currentThinkingID = nil
        }
        // Debug Mode: stream the model's reasoning into a collapsed thinking
        // row above the reply (the handler only fires when Debug Mode is on).
        brain.reasoningHandler = { [weak self] delta in
            guard let self else { return }
            if let id = self.currentThinkingID,
               let idx = self.messages.firstIndex(where: { $0.id == id }) {
                self.messages[idx].text += delta
            } else {
                let id = UUID()
                self.currentThinkingID = id
                self.messages.append(ChatMessage(id: id, author: .thinking, text: delta, timestamp: Date()))
            }
        }
        // Fires on every tool execution (not debug-gated): bring the thinking
        // indicator back while tools run between streamed text segments.
        brain.toolActivityHandler = { [weak self] in
            guard let self, self.isResponding else { return }
            self.isThinking = true
        }
        // Auto-cards from the plan-mutation tools: each card is its own coach
        // row, mirroring the tool-bubble mechanism so ordering stays
        // chronological during streaming.
        brain.chatCardHandler = { [weak self] card in
            guard let self else { return }
            self.messages.append(ChatMessage(author: .coach, text: "", timestamp: Date(), card: card))
            // Self-managing backends (Apple FM) stream one cumulative transcript
            // per turn — resetting the bubble there would duplicate its text.
            if !self.brain.backendManagesConversation { self.currentCoachID = nil }
        }
    }

    /// The message currently receiving streamed text — its `MarkdownText` treats
    /// an unterminated ```card fence as pending instead of a raw code block.
    var streamingMessageID: UUID? { isResponding ? currentCoachID : nil }

    /// Warm up the backend (Apple FM) so the first reply comes back faster.
    func prewarm() {
        brain.prewarm()
    }

    /// Drop text into the input field without sending it — the athlete reviews,
    /// edits, and sends. Used when arriving from a tapped message (see CoachRouter).
    func prefill(_ text: String) {
        inputText = text
        showGreeting = false
    }

    /// Send a question that was asked outside the chat; a draft in the input field stays.
    func ask(_ question: String) {
        guard !isResponding else { return prefill(question) }
        send(question)
    }

    func sendMessage() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isResponding else { return }
        inputText = ""
        send(text)
    }

    /// Re-send an earlier user message: rewind the conversation (UI + brain
    /// history) to just before it and send it again — e.g. after switching the
    /// model in Settings when the answer disappointed.
    func retry(_ message: ChatMessage) {
        guard message.isUser, !isResponding,
              let idx = messages.firstIndex(where: { $0.id == message.id }) else { return }
        // Ordinal among user messages — user chat messages map 1:1, in order,
        // onto the brain's user text turns.
        let ordinal = messages[...idx].count { $0.isUser }
        brain.rewind(toUserTurn: ordinal)
        messages.removeSubrange(idx...)
        send(message.text)
    }

    /// Cancel the in-flight response. Text already streamed stays in place.
    func stop() {
        respondTask?.cancel()
    }

    #if os(iOS)
    /// UIKit background task held for the duration of a send, so iOS grants ~30s
    /// of runtime after the app is backgrounded (e.g. the phone auto-locks while
    /// the athlete waits) — enough for a short reply to finish, or to return to
    /// the foreground and keep streaming.
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    private func beginBackgroundTask() {
        endBackgroundTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "coach-reply") { [weak self] in
            // Expiration is delivered on the main thread; end the task so iOS can
            // suspend. Whatever streamed is already kept by the cancellation path.
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }
    #endif

    private func send(_ text: String) {
        showGreeting = false
        messages.append(ChatMessage(author: .user, text: text, timestamp: Date()))
        // Persist the question immediately so a crash mid-reply doesn't lose it.
        persist()
        isResponding = true
        isThinking = true
        currentCoachID = nil
        currentThinkingID = nil
        respondTask = Task { [weak self] in
            await self?.deliver(text)
        }
    }

    private func deliver(_ text: String) async {
        #if os(iOS)
        // Keep the reply streaming across a brief lock/background (~30s of grace).
        beginBackgroundTask()
        defer { endBackgroundTask() }
        #endif
        var produced = false
        // A reply that outlives a reset must not write itself back into the chat.
        let session = seenResetCount

        // `onPartial` delivers cumulative text for the current segment. The
        // first chunk of a segment swaps the thinking indicator for a coach
        // bubble; later chunks update it in place. A tool call between segments
        // resets `currentCoachID` (see `attach()`), so text that follows starts
        // a new bubble *below* the tool call — preserving chronological order.
        let final = await brain.sendMessage(text) { [weak self] partial in
            guard let self, self.seenResetCount == session else { return }
            self.isThinking = false
            produced = true
            if let id = self.currentCoachID,
               let idx = self.messages.firstIndex(where: { $0.id == id }) {
                self.messages[idx].text = partial
            } else {
                let id = UUID()
                self.currentCoachID = id
                self.messages.append(ChatMessage(id: id, author: .coach, text: partial, timestamp: Date()))
            }
        }

        guard seenResetCount == session else { return }

        // Fallback: if no partial ever arrived, show the final text.
        if !produced && !final.isEmpty {
            messages.append(ChatMessage(author: .coach, text: final, timestamp: Date()))
        }
        // Web citations, cost and the long-term coach's advice are only known once the turn completes — they go on the
        // reply's final text bubble; one stopped before any text has none.
        if let idx = messages.lastIndex(where: { $0.isUser || ($0.author == .coach && $0.card == nil) }),
           !messages[idx].isUser {
            messages[idx].webCitations = brain.lastReplyWebCitations
            messages[idx].cost = brain.lastReplyCost
            messages[idx].advice = brain.lastReplyAdvice
        }
        isThinking = false
        isResponding = false
        respondTask = nil
        // Persist the completed turn (reply text + any cards) for the next launch.
        persist()
    }

    func reset() { brain.reset() }

    /// The model plan mode switches to, nil where there is none.
    var planModel: String? { brain.planModel }

    var isPlanning: Bool {
        get { brain.isPlanning }
        set { brain.setPlanning(newValue) }
    }

    private func clearTranscript() {
        seenResetCount = brain.resetCount
        respondTask?.cancel()
        respondTask = nil
        isThinking = false
        isResponding = false
        messages = []
        showGreeting = true
    }

    /// The coach bubbles that close a reply — the last text bubble before the next
    /// user message — and so carry the rating thumbs. Never the reply in flight.
    var rateableIDs: Set<UUID> {
        var ids: Set<UUID> = []
        var last: UUID?
        for message in messages {
            if message.isUser {
                if let last { ids.insert(last) }
                last = nil
            } else if message.author == .coach, message.card == nil, !message.text.isEmpty {
                last = message.id
            }
        }
        if !isResponding, let last { ids.insert(last) }
        return ids
    }

    /// Store the athlete's vote on a reply with everything a replay needs
    /// (`CoachBrain.ratingContext`). A changed vote rewrites the same file.
    func rate(_ message: ChatMessage, up: Bool, reasons: [String] = [], comment: String = "") {
        guard let idx = messages.firstIndex(where: { $0.id == message.id }),
              var rating = brain.ratingContext(forReplyTo: messages[...idx].count { $0.isUser }) else { return }
        let id = messages[idx].rating?.id ?? UUID().uuidString
        rating["id"] = id
        rating["timestamp"] = Date().timeIntervalSince1970
        rating["rating"] = up ? "up" : "down"
        rating["reasons"] = reasons
        rating["comment"] = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        rating["app_version"] = SettingsView.appVersion
        ReplyRatingStore.shared.save(id: id, rating)
        messages[idx].rating = ReplyRating(id: id, isUp: up)
        persist()
    }

    func clearRating(_ message: ChatMessage) {
        guard let idx = messages.firstIndex(where: { $0.id == message.id }), let rating = messages[idx].rating
        else { return }
        ReplyRatingStore.shared.delete(id: rating.id)
        messages[idx].rating = nil
        persist()
    }

    /// File a bug/feedback report: snapshot the current conversation transcript
    /// (plus the athlete's optional note) into the local `ReportStore`.
    func fileReport(note: String) {
        let transcript = messages.map { msg -> Report.Line in
            let text: String
            if msg.author == .tool, let e = msg.toolEvent {
                text = "\(e.name)(\(e.argumentsJSON)) → \(e.resultPreview)"
            } else if let card = msg.card {
                text = "[card] \(card)"
            } else {
                text = msg.text
            }
            return Report.Line(author: authorToken(msg.author), text: text, timestamp: msg.timestamp)
        }
        ReportStore.shared.add(note: note, transcript: transcript)
    }

    private func authorToken(_ author: ChatMessage.Author) -> String {
        switch author {
        case .user: return "user"
        case .coach: return "coach"
        case .tool: return "tool"
        case .thinking: return "thinking"
        }
    }
}

// MARK: - Chat View

struct CoachChatView: View {
    @Environment(CoachRouter.self) private var router
    @EnvironmentObject private var settings: AppSettings
    @State private var viewModel: ChatViewModel
    @FocusState private var inputFocused: Bool
    @State private var showReport = false
    @State private var followsReply = true
    /// The reply whose 👎 is being given its reasons.
    @State private var ratingDown: ChatMessage?
    /// What the athlete was about to do when their consent to cloud AI was missing.
    @State private var afterConsent: (() -> Void)?
    @State private var asksConsent = false
    @State private var explainsPlanning = false
    @State private var introducesPlanning = false
    /// Plan mode explains itself once, on the first tap that could turn it on.
    @AppStorage("plan_mode_explained") private var knowsPlanning = false
    @State private var showsModelSettings = false
    private let onBackendChanged: () -> Void

    init(brain: CoachBrain, onBackendChanged: @escaping () -> Void) {
        self.onBackendChanged = onBackendChanged
        _viewModel = State(initialValue: ChatViewModel(brain: brain))
    }

    /// Consume a prompt routed in from elsewhere, clearing it so later tab switches don't
    /// replay it. It is sent only if the athlete asked it with that tap and the coach is
    /// set up to answer; otherwise it waits in the input field. Intentionally
    /// does NOT raise the keyboard — forcing focus as the programmatic tab switch
    /// settles inside the NavigationStack can hang the UI on-device. The athlete
    /// taps the field to edit; the prompt is already there, waiting to be sent.
    private func consumePendingPrompt() {
        guard let prompt = router.pendingPrompt else { return }
        router.pendingPrompt = nil
        if prompt.sends, settings.canCoachAnswer {
            viewModel.ask(prompt.text)
        } else {
            viewModel.prefill(prompt.text)
        }
    }

    /// Runs `action`, once the athlete has consented to cloud AI if the backend needs it.
    private func withConsent(_ action: @escaping () -> Void) {
        guard settings.needsCloudConsent else { return action() }
        afterConsent = action
        asksConsent = true
    }

    /// What the Plan button does, nil without one. Plan mode needs a second model, which
    /// only OpenRouter has, once it is connected.
    private var planAction: (() -> Void)? {
        guard settings.selectedBackend == .openRouter, !settings.openRouterAPIKey.isEmpty else { return nil }
        return { withConsent(togglePlanning) }
    }

    private func togglePlanning() {
        if viewModel.planModel == nil {
            explainsPlanning = true
        } else if !knowsPlanning {
            knowsPlanning = true
            introducesPlanning = true
        } else {
            viewModel.isPlanning.toggle()
        }
    }

    /// A tap on a thumb: the active one withdraws the vote, 👎 asks for reasons first.
    private func rate(_ message: ChatMessage, up: Bool) {
        if message.activeRating?.isUp == up {
            viewModel.clearRating(message)
        } else if up {
            viewModel.rate(message, up: true)
        } else {
            ratingDown = message
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            transcript

            Divider()

            // Input bar
            InputBar(
                text: $viewModel.inputText,
                isFocused: $inputFocused,
                isResponding: viewModel.isResponding,
                planModel: viewModel.planModel,
                isPlanning: viewModel.isPlanning,
                onPlan: planAction,
                onSend: { withConsent { viewModel.sendMessage() } },
                onStop: { viewModel.stop() }
            )
        }
        // Workout cards push their detail view onto the chat's own stack.
        .navigationDestination(for: ChatCardDestination.self) { destination in
            switch destination {
            case .workout(let id): WorkoutDetailDestination(id: id)
            }
        }
        .onAppear {
            viewModel.attach()
            // A tap may have set the prompt before this view existed / appeared.
            consumePendingPrompt()
        }
        .onChange(of: router.pendingPrompt) { _, _ in consumePendingPrompt() }
        .task { viewModel.prewarm() }
        .background(Color.appBackground)
        #if os(iOS)
        .hidesNavigationBar()
        #endif
        .cloudConsentSheet(isPresented: $asksConsent, settings: settings, onBackendChanged: onBackendChanged) { afterConsent?() }
        .alert("Plan mode needs its own model", isPresented: $explainsPlanning) {
            Button("Choose Plan Model") { showsModelSettings = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It plans your season with a stronger model than the chat's, but both are set to the same one.")
        }
        .alert("Plan mode", isPresented: $introducesPlanning) {
            Button("Turn On") { viewModel.isPlanning = true }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("For the big questions: your season, the build-up to a race, the way back after a break. The coach answers with your stronger plan model, which takes longer and usually costs more.\n\nIt stays on for this chat until you tap the button again.")
        }
        .sheet(isPresented: $showsModelSettings) {
            NavigationStack {
                AIModelSettingsView(settings: settings, onBackendChanged: onBackendChanged)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showsModelSettings = false } }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 640)
            #endif
        }
        .sheet(isPresented: $showReport) {
            ReportComposerView(messageCount: viewModel.messages.count) { note in
                viewModel.fileReport(note: note)
            }
        }
        .sheet(item: $ratingDown) { message in
            RatingReasonsView { reasons, comment in
                viewModel.rate(message, up: false, reasons: reasons, comment: comment)
            }
        }
    }

    private var transcript: some View {
        let rateable = viewModel.rateableIDs
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if viewModel.showGreeting {
                        // At least the scroll viewport, so the greeting sits in the middle of
                        // an empty transcript, and scrolls where the keyboard leaves less.
                        ZStack {
                            Color.clear.containerRelativeFrame(.vertical)
                            GreetingView(text: viewModel.greeting, questions: viewModel.exampleQuestions) { question in
                                if settings.canCoachAnswer || settings.needsCloudConsent {
                                    withConsent { viewModel.ask(question) }
                                } else {
                                    viewModel.prefill(question)
                                }
                            }
                        }
                    }

                    ForEach(viewModel.messages) { message in
                        Group {
                            if let card = message.card {
                                ChatCardView(card: card)
                            } else if message.author == .tool {
                                ToolCallBubble(message: message)
                            } else if message.author == .thinking {
                                ThinkingBubble(message: message)
                            } else {
                                MessageBubble(
                                    message: message,
                                    isStreaming: message.id == viewModel.streamingMessageID,
                                    onRetry: message.isUser ? { withConsent { viewModel.retry(message) } } : nil,
                                    onRate: rateable.contains(message.id) ? { rate(message, up: $0) } : nil
                                )
                            }
                        }
                        .id(message.id)
                    }

                    if viewModel.isThinking {
                        ThinkingIndicator()
                            .id("thinking")
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            .safeAreaBar(edge: .top) {
                ScreenHeader("Coach") {
                    HStack(spacing: 0) {
                        Button { showReport = true } label: {
                            Image(systemName: "exclamationmark.bubble").headerSegment()
                        }
                        .buttonStyle(.plain)
                        .help("Report an issue")
                        Button { viewModel.reset() } label: {
                            Image(systemName: "arrow.counterclockwise").headerSegment()
                        }
                        .buttonStyle(.plain)
                        .help("Reset session")
                    }
                    .headerPill()
                }
                .padding(.horizontal)
                .padding(.vertical, Theme.Spacing.s)
            }
            // Dismiss the keyboard by dragging the message list, so it never
            // gets stuck covering the tab bar with no way back out.
            .scrollDismissesKeyboard(.interactively)
            // Tapping anywhere in the message area also dismisses it.
            .onTapGesture { inputFocused = false }
            .onChange(of: viewModel.messages.count) {
                // While the thinking dots are up they sit below the last
                // message — scroll to them, not the message, or an appended
                // tool bubble pushes them out of view.
                if viewModel.isThinking {
                    withAnimation { proxy.scrollTo("thinking", anchor: .bottom) }
                } else if let last = viewModel.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            // Follow a reply as it streams in, until the athlete takes the scroll over.
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { followsReply = false }
            }
            .onChange(of: viewModel.messages.last?.text) {
                if followsReply, let id = viewModel.streamingMessageID { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onChange(of: viewModel.isResponding) { _, isResponding in
                if isResponding {
                    followsReply = true
                } else if followsReply, let last = viewModel.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .onChange(of: viewModel.isThinking) {
                if viewModel.isThinking {
                    withAnimation { proxy.scrollTo("thinking", anchor: .bottom) }
                }
            }
        }
    }
}

// MARK: - Rating Reasons

/// Sheet behind a 👎: what was wrong with the reply, as fixed reasons plus free text.
private struct RatingReasonsView: View {
    let onSubmit: ([String], String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reasons: Set<String> = []
    @State private var comment = ""

    /// Stored token → label.
    private static let options = [
        ("wrong_numbers", "Wrong numbers"),
        ("ignored_limits", "Ignored my limits"),
        ("ignored_data", "Didn't use my data"),
        ("too_long", "Too long"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("What was wrong?") {
                    ForEach(Self.options, id: \.0) { token, label in
                        Button {
                            reasons.formSymmetricDifference([token])
                        } label: {
                            HStack {
                                Text(label).foregroundStyle(.primary)
                                Spacer()
                                if reasons.contains(token) { Image(systemName: "checkmark") }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section {
                    TextField("Anything else?", text: $comment, axis: .vertical)
                        .lineLimit(3...8)
                } footer: {
                    Text("Optional. The conversation, the coach's instructions and the data it looked up are saved with your rating on this device only — export them in Settings.")
                }
            }
            .navigationTitle("Rate this reply")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSubmit(Self.options.map(\.0).filter(reasons.contains), comment)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Report Composer

/// Sheet for filing a bug/feedback report from the chat. Captures the current
/// conversation transcript plus the athlete's optional description; saved
/// locally via `ReportStore` and copyable/resettable from Settings.
private struct ReportComposerView: View {
    let messageCount: Int
    let onSubmit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What went wrong?", text: $note, axis: .vertical)
                        .lineLimit(3...8)
                } header: {
                    Text("Description")
                } footer: {
                    Text("Optional. The current conversation (\(messageCount) message\(messageCount == 1 ? "" : "s")) is attached automatically. Reports are saved on this device only — copy or clear them in Settings → Developer.")
                }
            }
            .navigationTitle("Report an issue")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Submit") {
                        onSubmit(note)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Greeting View

private struct GreetingView: View {
    let text: String
    let questions: [String]
    let onAsk: (String) -> Void

    var body: some View {
        VStack(alignment: .center, spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
            VStack(spacing: Theme.Spacing.s) {
                ForEach(questions, id: \.self) { question in
                    Button { onAsk(question) } label: {
                        Text(question)
                            .font(.subheadline)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Theme.Spacing.l)
                            .padding(.vertical, Theme.Spacing.m + 2)
                            .cardSurface(padding: 0)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 420)
            .padding(.top, Theme.Spacing.s)
        }
        .padding()
    }
}

// MARK: - Message Bubble

private struct MessageBubble: View {
    let message: ChatMessage
    /// True while this bubble is still receiving streamed text — forwarded to
    /// `MarkdownText` so a half-arrived ```card token shows a placeholder.
    var isStreaming: Bool = false
    /// Set only for user messages: long-press → "Retry" re-sends this message
    /// against the conversation rewound to just before it.
    var onRetry: (() -> Void)? = nil
    /// Set only for the bubble that closes a coach reply: a thumb was tapped (`true` = 👍).
    var onRate: ((Bool) -> Void)? = nil

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if message.isUser { Spacer(minLength: 40) }

            VStack(alignment: message.isUser ? .trailing : .leading, spacing: 4) {
                Group {
                    if message.isUser {
                        // User input is plain text — no markdown interpretation.
                        Text(message.text)
                    } else {
                        // Coach replies are rendered as markdown.
                        MarkdownText(markdown: message.text, isStreaming: isStreaming)
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
                .foregroundStyle(message.isUser ? .white : .primary)
                .chatBubbleSurface(isUser: message.isUser)
                .contextMenu {
                    Button {
                        Clipboard.copy(message.text)
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    if let onRetry {
                        Button {
                            onRetry()
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                    }
                }

                if let advice = message.advice { LongTermAdviceBadge(advice: advice) }
                HStack(spacing: 4) {
                    if !message.webCitations.isEmpty {
                        WebSourcesBadge(citations: message.webCitations)
                    }
                    Text(message.timestamp, style: .time)
                    if let cost = message.cost {
                        Text("· \(USD.string(cost))")
                    }
                    if let onRate {
                        ForEach([true, false], id: \.self) { up in
                            Button { onRate(up) } label: {
                                Image(systemName: "hand.thumbs\(up ? "up" : "down")\(message.activeRating?.isUp == up ? ".fill" : "")")
                                    .font(.caption)
                                    .padding(Theme.Spacing.xs)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 4)
            }

            if !message.isUser { Spacer(minLength: 40) }
        }
    }
}

// MARK: - Web Sources Badge

/// Globe next to a reply's timestamp when it pulled in web-search results.
/// Hovering (macOS / iPad pointer) or tapping opens a popover listing the
/// cited sources as links. OpenRouter never exposes the search query itself —
/// the citations are all the provenance there is.
private struct WebSourcesBadge: View {
    let citations: [WebCitation]
    @State private var showSources = false

    var body: some View {
        Image(systemName: "globe")
            .contentShape(Rectangle())
            .onTapGesture { showSources = true }
            .onHover { if $0 { showSources = true } }
            .popover(isPresented: $showSources, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Web sources")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                    ForEach(citations, id: \.url) { citation in
                        if let url = URL(string: citation.url) {
                            Link(citation.title?.isEmpty == false ? citation.title! : citation.url, destination: url)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: 320, alignment: .leading)
                .presentationCompactAdaptation(.popover)
            }
    }
}

// MARK: - Long-term Coach Badge

/// Under a reply the long-term coach was asked for; opens what it was asked and what it said.
private struct LongTermAdviceBadge: View {
    let advice: LongTermAdvice
    @State private var showsAdvice = false

    var body: some View {
        Button { showsAdvice = true } label: {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: "binoculars.fill")
                Text("Asked the long-term coach")
                Chevron()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, Theme.Spacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .sheet(isPresented: $showsAdvice) { LongTermAdviceView(advice: advice) }
    }
}

private struct LongTermAdviceView: View {
    let advice: LongTermAdvice
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Your coach asked") { Text(advice.question) }
                Section {
                    MarkdownText(markdown: advice.answer)
                } header: {
                    Text("The answer")
                } footer: {
                    Text("Advice for your coach, from \(advice.model). Your coach decides what to make of it.")
                }
                Section("What it was told about you") {
                    Text(advice.facts).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .navigationTitle("Long-term Coach")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 560)
        #endif
    }
}

// MARK: - Thinking Bubble (Debug Mode)

/// The model's reasoning trace, one collapsed row per turn. Collapsed it shows
/// only a live character count while the trace streams in; expanding reveals
/// the full text.
private struct ThinkingBubble: View {
    let message: ChatMessage
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "brain")
                        .font(.caption2)
                    Text("thinking · \(message.text.count)")
                        .font(.system(.caption, design: .monospaced))
                        .fontWeight(.semibold)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(.purple)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Text(message.text)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.purple.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.purple.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 8)
    }
}

// MARK: - Tool Call Bubble (Debug Mode)

private struct ToolCallBubble: View {
    let message: ChatMessage
    @State private var expanded = false

    private var event: CoachToolEvent? { message.toolEvent }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .font(.caption2)
                    Text(event?.name ?? message.text)
                        .font(.system(.caption, design: .monospaced))
                        .fontWeight(.semibold)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .foregroundStyle(Theme.Palette.warning)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded, let event {
                VStack(alignment: .leading, spacing: 4) {
                    Text("args: \(event.argumentsJSON)")
                    Text("→ \(event.resultPreview)")
                        .foregroundStyle(.secondary)
                }
                .font(.system(.caption2, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.Palette.warning.opacity(0.08))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.Palette.warning.opacity(0.25), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 8)
    }
}

// MARK: - Thinking Indicator

private struct ThinkingIndicator: View {
    @State private var dotIndex = 0
    private let timer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {

            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(.secondary)
                        .frame(width: 8, height: 8)
                        .scaleEffect(i == dotIndex ? 1.3 : 0.8)
                        .animation(.easeInOut(duration: 0.3), value: dotIndex)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
            .glassSurface(cornerRadius: Theme.Radius.l)

            Spacer(minLength: 40)
        }
        .onReceive(timer) { _ in
            dotIndex = (dotIndex + 1) % 3
        }
    }
}

// MARK: - Input Bar

private struct InputBar: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    let isResponding: Bool
    let planModel: String?
    let isPlanning: Bool
    /// nil hides the plan button.
    let onPlan: (() -> Void)?
    let onSend: () -> Void
    let onStop: () -> Void

    /// One line of input — the buttons stay beside the last line as the field grows.
    private static let rowHeight: CGFloat = 42

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if isPlanning, let planModel {
                Text("Planning with \(planModel.split(separator: "/").last.map(String.init) ?? planModel) in this chat")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            messageRow
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.appBackground)
        .animation(.snappy, value: isPlanning)
    }

    private func planButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Plan", systemImage: isPlanning ? "binoculars.fill" : "binoculars")
                .labelStyle(.iconOnly)
                .font(.body.weight(.medium))
                .foregroundStyle(isPlanning ? Color.white : .primary)
                .frame(width: Self.rowHeight, height: Self.rowHeight)
                .background(isPlanning ? Color.blue : Color.appTertiaryBackground, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(isResponding)
        .sensoryFeedback(.selection, trigger: isPlanning)
        .help("Plan ahead with a stronger model")
    }

    private var messageRow: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if let onPlan { planButton(onPlan) }
            TextField(isPlanning ? "Plan ahead…" : "Message…", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.appTertiaryBackground)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .focused(isFocused)
                .disabled(isResponding)
                .onSubmit {
                    if !isResponding, canSend { onSend() }
                }

            if isResponding {
                Button(action: onStop) {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(Theme.Palette.danger)
                }
                .frame(minHeight: Self.rowHeight)
                .help("Stop generating")
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(canSend ? Color.blue : Color.appTertiaryLabel)
                }
                .frame(minHeight: Self.rowHeight)
                .disabled(!canSend)
            }
        }
    }

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Chat bubble surface

private extension View {
    /// Coach replies use a translucent Liquid Glass bubble; the athlete's own
    /// messages use a solid, flat color. The material difference is what
    /// separates AI insight from user input (docs/design.md §3, "Silent AI").
    @ViewBuilder
    func chatBubbleSurface(isUser: Bool) -> some View {
        if isUser {
            self.background(
                Color.blue,
                in: RoundedRectangle(cornerRadius: Theme.Radius.l, style: .continuous)
            )
        } else {
            self.glassSurface(cornerRadius: Theme.Radius.l)
        }
    }
}
