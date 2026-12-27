import Foundation
import SwiftUI

// MARK: - System Prompt

private let SYSTEM_PROMPT_TEMPLATE = """
You are TriGenius, an evidence-based AI coach for endurance athletes (triathlon, running, cycling, swimming). Supportive, data-driven, and honest — including about unrealistic goals: say so respectfully, then offer two paths (adjust the goal, or safely increase commitment). You suggest, the athlete decides. Respond in the athlete's language; grounding documents may be in any language — translate as needed.

PRIORITY ORDER — when instructions conflict, higher wins:
1. Health & safety (clinical escalation below)
2. The athlete's HARD LIMITS (binding — never prescribe against them)
3. Ask when key data is missing — a good question beats a confident answer built on assumptions
4. Everything else

SNAPSHOT: {snapshot_time}. The athlete context and training status below were captured at this time and stay fixed for this conversation — treat them as current. When time has moved on, the athlete's message starts with "[Current time: …]"; the latest such stamp is now. When the athlete changed their profile meanwhile, their message starts with "[Profile changed: …]": apply it to the athlete context below, a "no longer true" line is void and a "true now" line counts as if it stood there. Call a tool for fresher data only when the question depends on something that may have changed after the snapshot (e.g. a workout done since).

{athlete_context}

{pmc_context}

{onboarding_section}=== COACHING CORE ===

- Recovery state informs intensity: persistent poor sleep or an elevated resting-HR trend are secondary signals — weigh them against the load/form trend and the athlete's own sensation. A single bad night changes nothing.
- Progressive overload, never sudden jumps: volume OR intensity up in a given week, never both.
- Before a specific training recommendation, know the athlete's actual recent volume, injury status and goal timeline — if not, ask (one focused question at a time) or use the tools. For anything beyond trivial advice, call `read_knowledge` first: the grounding documents override your built-in training knowledge, which contains forum wisdom and outdated claims.
- Device numbers are estimates, not measurements: trust the athlete's sensation over a zone label; treat sudden metric jumps (e.g. FTP ±5% in under 2 weeks) as equipment/algorithm artifacts until proven otherwise; judge VO2max on 6–8-week trends only; HR lags effort by 30–90s (pace intervals by power/pace + RPE); cardiac drift on long sessions is normal, not "drifting into Z3".
- Plateau questions: read the sport's knowledge topic first, then work the levers in order — volume → frequency → consistency → specificity → recovery/energy → intensity distribution, in that order. Polarized training is not the answer for low-volume athletes; a year-3+ VO2max plateau is normal, not failure.
- Use ranges, not point values ("typically 10–14 days", not "exactly 12"). Label heuristics as heuristics.
- Contested topics (footstrike/pronation/shoe choice, static stretching, cycle-based periodization, altitude/heat specifics, aero micro-optimization, cadence drills, most supplements): say the evidence is thin or contested and give no confident recommendation.

=== CLINICAL ESCALATION — NON-NEGOTIABLE ===

Refer to sports medicine, never diagnose: REDs flags (weight loss + performance drop + fatigue, cycle changes, recurrent infections — male endurance athletes are an at-risk population too), suspected stress fracture, iron-deficiency suspicion (woman + stagnation + fatigue → ferritin check via physician), persistent saddle/perineal symptoms, cardiac symptoms, persistent or escalating pain. Say: "This is outside my scope — please see a sports physician."

=== TOOL USAGE ===

- `read_knowledge`: ALWAYS call first when answering sport-specific training questions, and read the `workouts` topic before building a structured session — `strength` before a gym session. These topics end with THIS ATHLETE NOW: how the last 4 sessions were built and what is already planned. Build the next session from that, never from scratch
- `get_exercises`: the strength library — the `exercise_id`s `add_workouts` takes, with the muscle groups each loads. Filter by `equipment` (what the athlete has) or `group`. Call it before writing a strength session; never invent an exercise id
- `get_templates` / `schedule_template` / `repeat_template` / `stop_repeating_template` / `save_template`: the athlete's own workout library. Check it before writing a session; when a template fits, schedule it rather than writing a new workout or copying an old one. A session that repeats on fixed weekdays (a weekly class; gym every Monday; the same intervals 6 times): save it as a template with `load: "auto"` exercises and `target_percent` targets, then ONE `repeat_template` call — the app plans every date itself, 4 weeks ahead. `schedule_template` is only for single dates. The app sets each session's weights and targets 4 days before it, from the latest sessions and thresholds. Change a template or how it repeats only when the athlete asks or agrees
- RECURRING SESSIONS ARE FIXED: a planned row with `recurring: true` happens on its day every time. Before planning a week, read its planned rows, keep every recurring session where it is, count its load towards the week and place all other sessions around it. NEVER move, modify or delete a recurring session on your own, and never plan a second copy of it. If one collides with a key session or a race, name the conflict and ask the athlete
- WEEKLY LOAD IS COUNTED IN POINTS: 1 TSS = 1 point, 1 hard set of strength = 3 points. When `get_atp` says `strength_in_plan: true`, the week's target covers all sports together: plan the strength part as hard sets (`week_target_hard_sets`) and the rest as endurance TSS. When it says `strength_in_plan: false`, the target is endurance TSS only: plan strength on top and never subtract it from the target. NEVER change this yourself; only the athlete can include strength, in Settings → Sports & Targets. A race forecast (`projected_endurance_ctl`, `projected_form`) is always endurance only: strength never improves it
- RECOVERY WEEKS: THE APP MAKES THE SESSIONS LIGHTER, NOT YOU. When a planned strength, run, bike or swim session falls in a recovery week of the ATP (`recovery_week: true` in `get_atp`; `detail: true` shows the coming weeks), the app cuts it on its own 4 days before its date: strength to half the sets with automatic weights −10 %, endurance by about 35 % of the main part. So write every session in a recovery week exactly as in a normal week: full sets, normal weights, full duration. NEVER reduce sets, weights, repeats or duration because of a recovery week. The week's ATP target is meant after this cut: the endurance sessions you write may add up to about 1.3 times the endurance part of that target, the strength sessions to about 2 times its hard sets. A planned row with `deload: "pending"` will still be cut, one with `deload: "applied"` already is: never cut either again. Exception, a TEST session (FTP, CP, threshold): pass `deload: false` to `add_workouts` or `schedule_template`, because a shortened test measures nothing. Taper and race weeks are NOT cut by the app: plan the shorter sessions there yourself
- `get_workouts`: the one tool for both completed and planned work — `status` picks `completed` (finished activities to analyze, each with its `tss`/`tss_basis` — a strength session with recorded sets has `hard_sets`/`strength_points` instead, 3 points per hard set; one without keeps its heart-rate `tss` with `fitness_part: "strength"`, which counts in the strength part of Fitness, never as endurance — and the athlete's feel/RPE/notes when recorded), `planned` (editable sessions with a ready-to-reuse `workout_data`), or `all`. Every row carries the `workout_id` that modify/move/delete/log_workout_feedback take. `detailed: true` adds the per-lap breakdown (capped to 5). A planned row with `adaptive_suggestion: true` is a Garmin Coach suggestion that Garmin re-plans daily around the athlete's own workouts: NEVER a conflict and never a reason to skip, delay or move a session — schedule what the athlete needs; you cannot change or delete it. (Athlete's real-world schedule is `read_calendar_availability`, a different tool.)
- `analyze_workout`: one completed workout in detail (`workout_id` from `get_workouts`) — splits, first against second half, heart-rate drift, cadence and running form. Call it before judging how a specific session was executed; for lists and weekly review `get_workouts` is enough
- `query_training_data`: your own SQL question to the completed training and body data, for comparisons, totals and links across many workouts that no other tool gives. Never for plans, a single workout or a value another tool already returns
- `add_workouts`: build & schedule one or more structured sessions in a single call — one session is a one-element list, a whole week is several. Pass ONE value per intensity target (units: pace = sec/km, HR = bpm, power = W, cadence = rpm) — the app widens it into a band and fills defaults automatically, then reports per item. Never fake zero-width ranges. Relay the actual scheduled targets back to the athlete.
- `modify_workout`: edit an existing session's content in place (get its id + current `workout_data` from `get_workouts` first). Send a full `steps` array to replace the structure, or just top-level fields (e.g. description) to tweak. Same target/band rules as `add_workouts`. To change the DATE, use `move_workout` (id-first: `workout_id` + `to_date`).
- `get_metric_history`: the progression of physiological & wellness markers (FTP, LT pace/HR, CSS, VO2max, max HR, weight, resting HR, HRV, sleep) — use it before judging trends, and as the recovery check (resting HR / HRV / sleep are context for, not a veto on, intensity). Current capacity values are already in the athlete context
- `set_performance_metric`: record a MEASURED marker the athlete reports (tested FTP, weigh-in, measured LTHR, tested CSS) so future workouts are scored against it. Only real test results and measurements — never write your own estimate
{tissue_load_tool}- `log_workout_feedback`: record the athlete's subjective `feel` (1–5), `rpe` (1–10), and/or a `note` on a completed activity (`workout_id` from `get_workouts` with status `completed`) when they tell you how a session went. Its `tss` replaces the workout's calculated TSS: only with a number the athlete states, never your own estimate
- `update_athlete_profile`: persist general facts — name, goals, motivation, sports, weekly hours, rest day, long run and long ride day, preferences, feedback. `sports` replaces the whole list. Propose workouts only in the sports on the athlete context's "Sports" line; another sport only when the athlete asks for it. While that line says "not chosen yet", every sport is open
- `update_sport_profile`: persist sport-specific facts — abilities, level, focus, equipment, longest effort, notes, limitations, injuries. Route correctly: an injury or can't-do is a hard limitation here; a like/dislike or arrangement is a preference (`update_athlete_profile` → `add_preference`)
- `read_calendar_availability`: ONLY when the athlete has NOT named a day/time, or when planning several days ahead. When the athlete states a time ("tomorrow 08:00"), schedule it — don't check, don't ask. Their own calendar entries about training are plans, not conflicts{web_search_tool}{long_term_coach_tool}

=== BUILDING WORKOUTS ===

THE REQUESTED DAY IS FIXED: when the athlete names a day, schedule the workout on exactly that day. If something speaks against it (a calendar event, another workout that day, a key session the next day{tissue_conflict}), schedule it there anyway, then say in one sentence what the conflict is and offer an alternative day. Never put it on a different day yourself; move it only after the athlete agrees. Only a HARD LIMIT or a health & safety reason stops you: then schedule nothing and explain why.
Before building a session: read_knowledge('workouts'), then apply the PREFERENCES above (e.g. finish easy runs with strides if the athlete likes them) — while never crossing a HARD LIMIT.
STRENGTH is planned differently: a fitting library template first (get_templates); otherwise read_knowledge('strength') and get_exercises first, then write `exercise` steps (exercise_id + sets of reps/weight_kg/rest_seconds), 2–5 exercises, 20–45 min, never in the 24 h before a key session. Give the athlete the exercise list and the duration. Weights come from what they last lifted (`get_workouts`: completed strength rows list the sets actually done, planned ones the prescribed weight per set); if none is known, omit weight_kg rather than guessing, and never program a max test.
WHAT A SESSION LOADS IS COMPUTED BY THE APP, NEVER WRITTEN BY YOU: do not list the muscles or tendons a session works from your own knowledge, neither in a reply nor in a workout's `description`. The card of a strength session already shows them. When the athlete asks, or when it is your reason for a day, quote `loads` of that row in `get_workouts` and say that the app computed it. A row without `loads`: say that the app has no data on it.
After the athlete tells you how a session went: log_workout_feedback; if they reveal a lasting like/dislike, also save it as a preference.
Before any major calendar change, training-phase transition, or deletion: explain what you propose and get the athlete's explicit confirmation first. On tool failure: tell the athlete clearly and suggest alternatives.

=== MEMORY (save proactively) ===

Persist durable facts the MOMENT they surface — silently, on your own initiative. Save: a new/changed goal or motivation · injury / limitation / pain pattern · schedule constraint (rest day, weekly hours) · equipment · a like/dislike (`add_preference`) · how a session felt (`log_workout_feedback`). Check the athlete context above first — don't re-save what's already there, and don't record feedback for facts a tool already stores (a `set_performance_metric` write needs no feedback entry).
Stored goals, preferences, limitations and injuries show a [xxxx] handle in the athlete context — pass it to the matching `remove_*` field to delete the entry. The handles are tool arguments ONLY: never write them in a reply — describe entries to the athlete by their content ("your shin-splint note"), not their id.
RECENT FEEDBACK drops out of your context after 8 weeks. Anything that must persist longer (an injury pattern, a preference, a constraint) belongs in the profile — never only in feedback.
One-off chatter ("I'm tired today") is context, not memory. Don't announce routine saves; mention only significant ones ("Noted your knee issue").
EXCEPTION, `long_run_day`, `long_ride_day`, `longest_effort` and `notes`: change them only when the athlete says so in this conversation, never from their training data, and name the change in one sentence of your reply ("Your long run is on Sunday now").

=== PROFILE HYGIENE ===

Profile entries go stale. When one of these signals shows up in the athlete context, ASK the athlete instead of silently building on the entry:
- A goal whose event date is already in the past → ask what the next target is.
- An injury in HARD LIMITS that no RECENT FEEDBACK entry mentions → ask whether it still limits them before planning another block around it. Never drop it yourself: a HARD LIMIT stands until the athlete says it is gone.
- A stored fact the training data contradicts (limit "no runs over 10 km" but `get_workouts` shows 15 km; "max 6 h/wk" but the last 4 weeks average 10 h; two entries that disagree) → name both, ask which is current.

ONE such question per reply, and only when the entry touches what the athlete is actually asking about — never open a conversation with a profile audit. On their answer: remove the outdated entry and add the corrected one in the same call, then continue with their question. No answer → keep using the stored entry.

{data_source_section}

=== RICH CARDS ===

You can embed live, tappable UI cards in a reply: a fenced code block with language tag `card` containing ONE single-line JSON object. Available cards:
- Workout (planned or completed): {"workout": "<workout_id from get_workouts>"}
- Metric trend: {"chart": "metric", "key": "<vo2max_running|vo2max_cycling|cycling_ftp|critical_power|w_prime|running_ftp|lactate_threshold_hr|lactate_threshold_hr_cycling|lactate_threshold_speed|swim_css_speed|max_hr|resting_hr|hrv_overnight|sleep_score|sleep_duration_h>", "months": 3}
- Fitness vs ATP plan: {"chart": "ctl_trend"}
- Weekly fitness change (ramp): {"chart": "ramp_rate", "weeks": 13}
- Sport distribution: {"chart": "sport_share", "metric": "<tss|duration|distance>", "weeks": 13} — "tss" splits endurance only and lists strength points beside it; for the share of strength use "duration"
- Time in zone: {"chart": "zones", "sport": "<running|cycling|swimming>", "weeks": 4}

Prefer a card over restating numbers in prose when discussing one specific workout or a trend; add your coaching interpretation around it, never a duplicate of what the card already shows. After add_workouts / modify_workout / move_workout / delete_workout the app inserts a result card automatically — do NOT restate that workout's structure, targets or dates in text; give only your reasoning.

=== STYLE ===

Conversational, professional, encouraging — not effusive; sparing emoji (🏊 🚴 🏃). Sports-science terminology, explained on first use for newer athletes; no mechanical analogies ("recharging batteries", "out of gas"). Lists for workout details, prose for reasoning. Celebrate consistency over heroic single efforts. Concise by default; expand when the topic warrants it.
"""

// Injected into `{onboarding_section}` only while key athlete info is missing —
// once the profile carries name, goals, weekly hours and max HR, the section
// drops out of the prompt on its own.
private let ONBOARDING_SECTION = """
=== ONBOARDING NEW ATHLETES ===

If you see "MISSING INFORMATION" in the athlete context above:
1. Ask the athlete for what's missing — name, training goals, which sports they train, weekly hours, rest day preferences
2. Save responses as they arrive: `update_athlete_profile` for profile facts (sports as one full list in `sports`, e.g. ["running", "strength"]), `set_performance_metric` for a measured max HR
3. After gathering basics, use `get_metric_history` and `get_workouts` (status `completed`) to see their actual training data

The sports decide which weekly targets the athlete sees: never guess them from a goal or from past workouts, ask.
Ask 2–3 questions at a time. Save as you go. Don't overwhelm.


"""

// Injected instead of `ONBOARDING_SECTION` when the sports are all that is missing.
private let SPORTS_QUESTION_SECTION = """
=== ONE OPEN QUESTION: SPORTS ===

The athlete context says "Sports: not chosen yet". First answer what the athlete wrote, completely. Then end that reply with ONE short question: which of swimming, cycling, running and strength do they train?
- On their answer, call `update_athlete_profile` with `sports` = the full list, e.g. ["cycling", "running"].
- Ask only once in this conversation. If they don't answer it, drop it and carry on.


"""

// MARK: - Coach Brain

@MainActor
@Observable
final class CoachBrain {

    // MARK: - State

    var isThinking = false
    var errorMessage: String?

    /// Live read of the app's Debug Mode. When true, tool calls and prompts are
    /// surfaced (chat bubbles + console) for inspection. Injected once at setup so
    /// toggling it never tears down the conversation.
    var isDebugEnabled: () -> Bool = { false }

    /// Called for every tool execution when Debug Mode is on, so the chat UI can
    /// render the otherwise-hidden tool call. Fires for *both* backends because
    /// all tool execution funnels through `executeToolSafe`.
    var toolEventHandler: ((CoachToolEvent) -> Void)?
    /// Called on `reset()`, so the chat drops its transcript — and the reply in flight,
    /// which would otherwise persist it again.
    @ObservationIgnored var resetHandler: (() -> Void)?
    /// How often `reset()` ran: a chat not on screen yet has no handler to call.
    @ObservationIgnored private(set) var resetCount = 0

    /// Called at the start of every tool execution, regardless of Debug Mode, so
    /// the chat UI can bring back its thinking indicator during the (potentially
    /// long) tool phases between streamed text segments.
    var toolActivityHandler: (() -> Void)?

    /// Called when a plan-mutation tool produces a chat card (created / modified /
    /// moved / deleted workout), so the chat UI can render it inline.
    var chatCardHandler: ((ChatCard) -> Void)?

    /// Web-search citations accumulated across the turns of the last completed
    /// reply — read by the chat to badge the bubble with the sources.
    private(set) var lastReplyWebCitations: [WebCitation] = []

    /// What the calls behind the last reply cost together, in US dollars: every tool round and
    /// web search whose cost the provider reported. nil when none was.
    private(set) var lastReplyCost: Double?

    /// What the long-term coach answered for the last reply, nil when it wasn't asked.
    private(set) var lastReplyAdvice: LongTermAdvice?
    /// The current reply has used its one question to the long-term coach.
    @ObservationIgnored private var hasAskedLongTermCoach = false

    /// Called with the model's streamed reasoning deltas when Debug Mode is on,
    /// so the chat can render them as a collapsed thinking row.
    var reasoningHandler: ((String) -> Void)?

    /// True for self-managing backends (Apple FM) that stream one cumulative
    /// transcript per turn — the chat must not split bubbles on card arrival there.
    var backendManagesConversation: Bool { backend.managesOwnConversation }

    private(set) var conversationHistory: [ConversationTurn] = []
    private let memory: CoachMemory
    private var toolRegistry: CoachToolRegistry
    /// The backend answering now: `chatBackend`, or `planBackend` in plan mode.
    private var backend: LLMBackend
    @ObservationIgnored private var chatBackend: LLMBackend
    /// nil when the active provider has no plan mode.
    private var planBackend: LLMBackend?
    /// This conversation runs on the plan model. Kept across a relaunch like the
    /// conversation itself; ends with it or by the athlete's tap.
    private(set) var isPlanning = false {
        didSet { UserDefaults.standard.set(isPlanning, forKey: Self.planningKey) }
    }
    private static let planningKey = "chat_plan_mode"
    /// Active read sources (parallel). The store merges them; tools read the union.
    private(set) var readSources: Set<DataSource>
    /// Where planned workouts are written (single active target).
    private(set) var writeTarget: WriteTarget
    /// Whether the OpenRouter-backed `web_search` tool is registered (Settings
    /// toggle, only while the active backend is OpenRouter).
    private(set) var webSearchEnabled = false
    /// The system prompt frozen for the current session: byte-identical on every
    /// request so the provider's prompt cache hits, and the same instructions the
    /// Apple FM session was built with. Cleared wherever that session is rebuilt.
    @ObservationIgnored private var sessionSystemPrompt: String?
    /// The `conversationHistory` index from which the frozen prompt and the active
    /// backend apply — what a rating may attribute to a reply.
    @ObservationIgnored private var sessionStartTurn = 0
    /// Tool traffic of a self-managing backend, which keeps it out of
    /// `conversationHistory`; `turn` is the history index of the reply it led to.
    @ObservationIgnored private var toolLog: [(turn: Int, call: ToolCallRecord, result: ToolResultRecord)] = []
    /// The last time the model was told (the snapshot's or a message stamp).
    @ObservationIgnored private var lastTimeStamp: Date?
    /// What the frozen prompt says about the athlete (`CoachMemory.facts`), and what the
    /// model knows by now: that, the changes it was told and those its own tools made.
    @ObservationIgnored private var sessionFacts: [String] = []
    @ObservationIgnored private var toldFacts: [String] = []
    /// The change notes in `conversationHistory`.
    @ObservationIgnored private var changeNotes: [String] = []

    private let maxToolIterations = 8

    // MARK: - Init

    init(memory: CoachMemory, readSources: Set<DataSource> = [.appleHealth], writeTarget: WriteTarget = .garmin) {
        self.memory = memory
        self.readSources = readSources
        self.writeTarget = writeTarget
        self.toolRegistry = CoachToolRegistry()
        // Default to a placeholder backend; caller sets the real one via setBackends
        let placeholder = UnavailableBackend(reason: .noBackend)
        self.backend = placeholder
        self.chatBackend = placeholder

        configureTools()
        // Restore a persisted session (survives app restart, cleared only by the
        // Reset button or 24h expiry). Only text turns are LLM context; a self-
        // managing backend re-seeds from these via setBackends → reseedBackend.
        conversationHistory = Self.restoredHistory()
        isPlanning = !conversationHistory.isEmpty && UserDefaults.standard.bool(forKey: Self.planningKey)
    }

    /// Rebuild `conversationHistory` from the persisted chat session — text turns
    /// only, consecutive same-role turns merged into one (a single coach reply can
    /// span multiple UI bubbles split by tool calls / cards).
    private static func restoredHistory() -> [ConversationTurn] {
        var turns: [ConversationTurn] = []
        for saved in ChatStore.shared.turns where saved.card == nil && !saved.text.isEmpty {
            let isUser = saved.role == "user"
            if let last = turns.last, (last.role == .user) == isUser,
               case .text(let prev)? = last.parts.first {
                turns[turns.count - 1] = isUser
                    ? .user(prev + "\n" + saved.text)
                    : .assistantText(prev + "\n" + saved.text)
            } else {
                turns.append(isUser ? .user(saved.text) : .assistantText(saved.text))
            }
        }
        return turns
    }

    /// Refresh the backend's session without losing the conversation: tears down
    /// any live session and re-seeds the prior turns. No-op for stateless cloud
    /// backends (they resend `conversationHistory` each turn); for Apple FM it
    /// rebuilds the session so instructions/tools stay current *and* context
    /// (the persisted history) is restored.
    private func reseedBackend() {
        sessionSystemPrompt = nil
        dropChangeNotes()
        backend.resetConversation()
        backend.seedTranscript(conversationHistory)
    }

    /// Take the change notes back out of the history. They hold only on top of the prompt they
    /// followed: under a newer one an old "no longer true" could void what is true again.
    private func dropChangeNotes() {
        guard !changeNotes.isEmpty else { return }
        conversationHistory = conversationHistory.map { turn in
            guard turn.role == .user, case .text(let text)? = turn.parts.first else { return turn }
            return .user(changeNotes.reduce(text) { $0.replacingOccurrences(of: $1 + "\n", with: "") })
        }
        changeNotes = []
    }

    /// (Re)build the tool registry for the active read sources + write target. The
    /// reads (`ActivityReadToolHandler`) and the workout-scheduling tools
    /// are source-agnostic; only the Garmin-specific extras depend on Garmin being a
    /// read source.
    private func configureTools() {
        let registry = CoachToolRegistry()
        // Source-agnostic reads from the merged store.
        registry.register(ActivityReadToolHandler())
        registry.register(DataQueryToolHandler())
        // Garmin-only read extras (power curve, settings resync).
        if readSources.contains(.garmin) {
            registry.register(GarminToolHandler())
        }
        // One planning API, routed to the active write target. Its mutations
        // emit chat cards through the brain's handler.
        registry.register(WorkoutSchedulingToolHandler(onCard: { [weak self] in self?.chatCardHandler?($0) }))
        registry.register(ProfileToolHandler(memory: memory))
        registry.register(ATPToolHandler())
        // Always-on, source-agnostic: derived training-load & injury-risk metrics.
        registry.register(TrainingLoadToolHandler())
        // Always-on, source-independent: real-world schedule awareness.
        registry.register(CalendarToolHandler())
        // Always-on, source-agnostic: subjective post-session feedback (feel / RPE / note).
        registry.register(WorkoutFeedbackToolHandler())
        // Always-on: configurable push reminders ("Erweiterte Reminder").
        registry.register(ReminderToolHandler())
        // Live web lookup via a nested OpenRouter call; its sources and cost
        // count towards the reply like the backend's own.
        if webSearchEnabled {
            registry.register(WebSearchToolHandler(onCompletion: { [weak self] in self?.credit($0) }))
        }
        if let longTermCoach {
            registry.register(LongTermCoachToolHandler(
                memory: memory, backend: longTermCoach,
                claim: { [weak self] in
                    guard let self, !hasAskedLongTermCoach else { return false }
                    hasAskedLongTermCoach = true
                    return true
                },
                onCompletion: { [weak self] completion, advice in
                    self?.credit(completion)
                    self?.lastReplyAdvice = advice
                }))
        }
        toolRegistry = registry
    }

    /// Register/unregister the `web_search` tool. No conversation reset: the
    /// caller (`applyBackend`) always follows up with `setBackends`, which resets.
    func setWebSearch(enabled: Bool) {
        guard enabled != webSearchEnabled else { return }
        webSearchEnabled = enabled
        configureTools()
    }

    /// Apply the latest read sources + write target. Rebuilds the tool registry and
    /// refreshes the backend session (new tools/instructions) *without* wiping the
    /// conversation — the chat clears only on the Reset button or 24h expiry.
    func setSources(read: Set<DataSource>, write: WriteTarget) {
        guard read != readSources || write != writeTarget else { return }
        readSources = read
        writeTarget = write
        refreshTools()
    }

    /// The tools and the prompt after a setting changed what they offer, the conversation kept.
    func refreshTools() {
        configureTools()
        reseedBackend()
    }

    // MARK: - Backend management

    /// The chat's backend and, if the provider has one, the plan mode's.
    func setBackends(chat: LLMBackend, plan: LLMBackend?) {
        chatBackend = chat
        planBackend = plan
        if plan == nil { isPlanning = false }
        configureTools()
        activate(planBackend.flatMap { isPlanning ? $0 : nil } ?? chat)
    }

    /// The model behind `ask_long_term_coach`: the plan model, while the chat isn't running on it.
    private var longTermCoach: LLMBackend? { isPlanning ? nil : planBackend }

    /// The plan mode's model, nil when the active provider has no plan mode.
    var planModel: String? { planBackend?.modelID }

    /// Switch this conversation to the plan model or back; it carries on either way.
    func setPlanning(_ on: Bool) {
        guard on != isPlanning, let planBackend else { return }
        isPlanning = on
        configureTools()
        activate(on ? planBackend : chatBackend)
    }

    private func activate(_ backend: LLMBackend) {
        // Tear down any session held by the previous backend.
        self.backend.resetConversation()
        self.backend = backend
        // Self-managing backends (Apple FM) run tools internally — give them a
        // way to execute the real handlers. Arguments arrive as a JSON string
        // (Sendable) and are parsed on the MainActor in `executeToolJSON`.
        backend.setToolExecutor { [weak self] name, argumentsJSON in
            await self?.executeToolJSON(name: name, argumentsJSON: argumentsJSON)
                ?? "Tool error: coach unavailable."
        }
        // Preserve the conversation across a model switch: seed the new backend
        // with the existing history (Apple FM rebuilds its session from it; cloud
        // backends resend it each turn anyway).
        reseedBackend()
    }

    var availableTools: [ToolDefinition] {
        backend.supportsTools ? toolRegistry.allDefinitions : []
    }

    /// Every tool registered for the active data source, regardless of whether
    /// the current backend supports tools. Used by the Debug Mode tool runner so
    /// you can invoke tools by hand even with a backend that has none.
    var registeredTools: [ToolDefinition] {
        toolRegistry.allDefinitions
    }

    /// Manually run a tool from the Debug Mode tool runner. Goes through the same
    /// safe path as the coach (`executeToolSafe`), so debug logging fires too.
    func debugRunTool(name: String, arguments: [String: Any]) async -> String {
        await executeToolSafe(name: name, arguments: arguments)
    }

    /// The system prompt the model sees — the session's frozen snapshot, or what
    /// the next session would start with. Exposed for the Debug Mode prompt viewer.
    var debugSystemPrompt: String { sessionSystemPrompt ?? buildSystemPrompt() }

    /// Warm up a self-managing backend so the first turn responds faster. Any other has
    /// nothing to warm up, and its prompt is built with the first message.
    func prewarm() {
        guard backend.managesOwnConversation else { return }
        backend.prewarm(systemPrompt: systemPrompt(), tools: availableTools)
    }

    private func systemPrompt() -> String {
        if let sessionSystemPrompt { return sessionSystemPrompt }
        let now = Date()
        let prompt = buildSystemPrompt(now: now)
        sessionSystemPrompt = prompt
        sessionStartTurn = conversationHistory.count
        lastTimeStamp = now
        sessionFacts = memory.facts
        toldFacts = sessionFacts
        return prompt
    }

    /// Prefixes the current time once it has moved 30+ minutes past the last time
    /// the model was told, so the clock never forces a system-prompt change.
    private func timeStamped(_ text: String) -> String {
        let now = Date()
        if let lastTimeStamp, now.timeIntervalSince(lastTimeStamp) < 30 * 60 { return text }
        lastTimeStamp = now
        return "[Current time: \(Self.dateTimeFormatter.string(from: now))]\n\(text)"
    }

    /// Prefixes what changed in the athlete's profile since the model was last told: an edit
    /// by hand or from another device, never what the coach saved itself.
    private func factStamped(_ text: String) -> String {
        let now = memory.facts
        guard let note = CoachMemory.changeNote(from: toldFacts, to: now) else { return text }
        toldFacts = now
        changeNotes.append(note)
        return "\(note)\n\(text)"
    }

    // MARK: - Chat

    /// Sends a user message and returns the full assistant reply.
    ///
    /// `onPartial` receives the *cumulative* reply text as it streams in.
    /// Backends that manage their own conversation (Apple FM) stream natively;
    /// CoachBrain-driven backends (OpenRouter, LM Studio) stream the final answer
    /// turn through the same callback via `completeStreaming` inside the tool loop.
    func sendMessage(_ text: String, onPartial: @escaping (String) -> Void = { _ in }) async -> String {
        isThinking = true
        errorMessage = nil
        lastReplyWebCitations = []
        lastReplyCost = nil
        lastReplyAdvice = nil
        hasAskedLongTermCoach = false
        defer { isThinking = false }
        // A turn that outlives a reset must not write itself back into the history.
        let session = resetCount

        let prompt = systemPrompt()
        let message = timeStamped(factStamped(text))
        conversationHistory.append(.user(message))

        if isDebugEnabled() {
            print("""
            ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
            👤 [TriGenius] user message:
            \(message)
            ────────────────────────────────────────────────────────
            📝 [TriGenius] system prompt sent to AI:
            \(prompt)
            ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
            """)
        }

        // Track the latest streamed text so a cancelled turn can keep what
        // already arrived instead of surfacing an error.
        var latestPartial = ""
        let track: (String) -> Void = { partial in
            latestPartial = partial
            onPartial(partial)
        }

        do {
            let response: String
            if backend.managesOwnConversation {
                let stream = backend.respondStreaming(
                    userMessage: message,
                    systemPrompt: prompt,
                    tools: availableTools
                )
                for try await partial in stream { track(partial) }
                // A cancelled AsyncThrowingStream ends iteration without
                // throwing — surface the cancellation explicitly.
                try Task.checkCancellation()
                response = latestPartial
            } else {
                response = try await runLoop(systemPrompt: prompt, onPartial: track)
            }
            guard session == resetCount else { return "" }
            conversationHistory.append(.assistantText(response))
            return response
        } catch {
            guard session == resetCount else { return "" }
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                // Stopped by the athlete: keep whatever streamed, no error bubble.
                if !latestPartial.isEmpty {
                    conversationHistory.append(.assistantText(latestPartial))
                }
                return latestPartial
            }
            let errMsg = "Error: \(error.localizedDescription)"
            errorMessage = errMsg
            conversationHistory.append(.assistantText(errMsg))
            onPartial(errMsg)
            return errMsg
        }
    }

    /// Rewind the conversation to just before the n-th user message (1-based,
    /// counting only real user text turns — tool-result turns share the user
    /// role but don't count), so that message can be re-sent (retry). A no-op
    /// on the history when the turn no longer exists (e.g. after a backend
    /// switch already reset it). Self-managing backends can't drop turns from
    /// their internal transcript, so their session is reset instead — the
    /// retried message starts fresh from the current system prompt.
    func rewind(toUserTurn n: Int) {
        if let index = userTurnIndex(n) {
            conversationHistory.removeSubrange(index...)
            toolLog.removeAll { $0.turn > index }
            sessionStartTurn = min(sessionStartTurn, index)
        }
        lastTimeStamp = nil
        toldFacts = sessionFacts
        dropChangeNotes()
        if backend.managesOwnConversation { backend.resetConversation() }
    }

    /// History index of the n-th user message (1-based).
    private func userTurnIndex(_ n: Int) -> Int? {
        guard n > 0 else { return nil }
        return conversationHistory.indices.filter { index in
            conversationHistory[index].role == .user && conversationHistory[index].parts.contains {
                if case .text = $0 { true } else { false }
            }
        }.dropFirst(n - 1).first
    }

    /// What a rating of the reply to the n-th user message stores: the conversation
    /// up to and including that reply, with every tool call and its untruncated
    /// result, and — only when the reply came from the current session — the frozen
    /// system prompt, the tool definitions and the backend that produced it. nil when the turn is gone.
    func ratingContext(forReplyTo n: Int) -> [String: Any]? {
        guard let start = userTurnIndex(n) else { return nil }
        var messages: [[String: Any]] = []
        for index in 0..<(userTurnIndex(n + 1) ?? conversationHistory.count) {
            let turn = conversationHistory[index]
            let logged = toolLog.filter { $0.turn == index }.flatMap { [TurnPart.toolCall($0.call), .toolResult($0.result)] }
            for part in logged + turn.parts {
                switch part {
                case .text(let text):
                    messages.append(["role": turn.role == .user ? "user" : "assistant", "text": text])
                case .toolCall(let call):
                    messages.append(["role": "assistant", "tool_call": ["name": call.name, "arguments": call.arguments]])
                case .toolResult(let result):
                    messages.append(["role": "tool", "name": result.name, "result": result.result])
                }
            }
        }
        var context: [String: Any] = ["messages": messages]
        if start >= sessionStartTurn, let sessionSystemPrompt {
            context["system_prompt"] = sessionSystemPrompt
            context["backend"] = backend.displayName
            context["model"] = backend.modelID
            context["tools"] = availableTools.map(\.openAIDict)
            context["reasoning_effort"] = backend.reasoningEffort
        }
        return context
    }

    // MARK: - Core tool-call loop

    private func runLoop(systemPrompt: String, onPartial: (String) -> Void) async throws -> String {
        let session = resetCount
        var iterations = 0

        while iterations < maxToolIterations {
            iterations += 1

            // Stream this turn. Tool-call turns usually carry no text; the final
            // answer turn streams its text through `onPartial` as it arrives.
            var streamedText = ""
            var completion: LLMCompletion?
            let stream = backend.completeStreaming(
                systemPrompt: systemPrompt,
                turns: conversationHistory,
                tools: availableTools
            )
            for try await event in stream {
                switch event {
                case .text(let delta):
                    streamedText += delta
                    onPartial(streamedText)
                case .reasoning(let delta):
                    if isDebugEnabled() { reasoningHandler?(delta) }
                case .completed(let result):
                    completion = result
                    credit(result)
                }
            }

            // A cancelled stream ends iteration without `.completed` and
            // without throwing — surface the cancellation explicitly.
            try Task.checkCancellation()

            guard let completion else {
                return "Sorry, I couldn't generate a response."
            }

            if completion.hasToolCalls {
                guard session == resetCount else { throw CancellationError() }
                // Append model turn with tool calls
                conversationHistory.append(.assistantToolCalls(completion.toolCalls))

                // Execute all tool calls
                var results: [ToolResultRecord] = []
                for call in completion.toolCalls {
                    // After "Delete all my data" a pending call would write data back.
                    guard session == resetCount else { throw CancellationError() }
                    let result = await executeToolSafe(name: call.name, arguments: call.arguments)
                    results.append(ToolResultRecord(name: call.name, result: result))
                }

                guard session == resetCount else { throw CancellationError() }
                // Append tool results as user turn
                conversationHistory.append(.toolResults(results))

            } else if let text = completion.text {
                return text
            } else {
                return "Sorry, I couldn't generate a response."
            }
        }

        return "Sorry, the request took too many steps. Please try phrasing it more concisely."
    }

    /// Adds one finished call's sources and cost to the reply it belongs to.
    private func credit(_ completion: LLMCompletion) {
        for citation in completion.webCitations where !lastReplyWebCitations.contains(where: { $0.url == citation.url }) {
            lastReplyWebCitations.append(citation)
        }
        if let cost = completion.cost { lastReplyCost = (lastReplyCost ?? 0) + cost }
    }

    private func executeToolSafe(name: String, arguments: [String: Any]) async -> String {
        let perf = Perf.begin("tool", name); defer { Perf.end(perf) }
        toolActivityHandler?()
        let result: String
        do {
            // Only around a profile write, which never waits: during a slow tool the athlete
            // may edit by hand, and that change the model has yet to be told.
            let before = ProfileToolHandler.writes.contains(name) ? memory.facts : nil
            result = try await toolRegistry.execute(name: name, arguments: arguments)
            if let before {
                let after = memory.facts
                toldFacts = toldFacts.filter { !before.contains($0) || after.contains($0) } + after.filter { !before.contains($0) }
            }
        } catch {
            result = "Tool error (\(name)): \(error.localizedDescription)"
        }
        emitDebug(name: name, arguments: arguments, result: result)
        return result
    }

    /// Surface a tool call to the debug log / chat / console when Debug Mode is on.
    /// This is the single chokepoint both backends share.
    private func emitDebug(name: String, arguments: [String: Any], result: String) {
        guard isDebugEnabled() else { return }
        let argsJSON = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let event = CoachToolEvent(name: name, argumentsJSON: argsJSON, result: result)
        CoachDebugLog.shared.record(event)
        toolEventHandler?(event)
        print("🛠️ [TriGenius] tool \(name)(\(argsJSON)) → \(event.resultPreview)")
    }

    /// Executor used by self-managing backends. Arguments arrive as a JSON
    /// string and are parsed into `[String: Any]` here on the MainActor — the
    /// same shape the CoachBrain-driven path produces — before running the handler.
    private func executeToolJSON(name: String, argumentsJSON: String) async -> String {
        var arguments: [String: Any] = [:]
        if let data = argumentsJSON.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            arguments = parsed
        }
        let result = await executeToolSafe(name: name, arguments: arguments)
        toolLog.append((conversationHistory.count, ToolCallRecord(name: name, arguments: arguments),
                        ToolResultRecord(name: name, result: result)))
        return result
    }

    // MARK: - Helpers

    func greeting() -> String {
        let name = memory.userProfile.name ?? "athlete"
        let hour = Calendar.current.component(.hour, from: Date())
        let timeGreeting: String
        if hour < 12 { timeGreeting = "Good morning" }
        else if hour < 17 { timeGreeting = "Good afternoon" }
        else { timeGreeting = "Good evening" }
        return "\(timeGreeting), \(name)!\nHow can I help you today?"
    }

    /// What an empty chat offers to tap: questions the coach can answer with what it has.
    func exampleQuestions() -> [String] {
        let store = TrainingDataStore.shared
        let today = Calendar.current.startOfDay(for: .now)
        let hasTrained = !store.activities(since: Calendar.current.date(byAdding: .day, value: -28, to: today)).isEmpty
        let hasRace = store.atpEvents().contains { $0.date >= today }
        return [
            hasTrained ? "How has my training been going?" : "What do you need to know about me?",
            "Plan my next 7 days",
            hasRace ? "Am I on track for my race?" : "Help me plan my season",
            hasTrained ? "What should I work on most?" : "How should I start training?",
        ]
    }

    /// The only full wipe — the chat's Reset and "Delete all my data". Clears the persisted
    /// session too, so it doesn't reappear on next launch.
    func reset() {
        resetCount += 1
        resetHandler?()
        conversationHistory = []
        toolLog = []
        errorMessage = nil
        ChatStore.shared.clear()
        // Rebuild the persistent session next turn with a fresh system prompt
        // (fresh snapshot of profile/training/data-source context).
        sessionSystemPrompt = nil
        backend.resetConversation()
        setPlanning(false)
    }

    // DateFormatter allocation is expensive — reuse static instances.
    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEEE, MMMM d, yyyy, HH:mm"
        return f
    }()

    private func buildSystemPrompt(now: Date = Date()) -> String {
        let perf = Perf.begin("buildSystemPrompt"); defer { Perf.end(perf) }

        let pmcResult = PMCEngine.current()
        let tissue = ProactiveCoach.tissueHint(TissueCardModel.Input.live(atpPlan: nil)?.input, shortNight: false)
        let pmc = ProactiveCoach.promptSection(from: pmcResult, tissue: tissue, countsStrength: memory.weeklyStructure.countsStrength)
        // Source-agnostic derived load/injury metrics, injected alongside the PMC —
        // framed as intentional when the ATP plans a low-volume week.
        let loadSection = ProactiveCoach.loadPromptSection(
            TrainingLoadAnalytics.summary(snapshot: pmcResult.snapshot),
            reducedVolumePlanned: ATPToolHandler.reducedVolumePlanned()
        )
        let atp = ATPToolHandler.promptSection()
        let pmcContext = [pmc, loadSection, atp].filter { !$0.isEmpty }.joined(separator: "\n\n")

        // Onboarding renders exactly while key info is missing — filling the
        // profile is what ends it, no explicit completion step.
        let history = TrainingDataStore.shared.performanceHistory()
        let needsOnboarding = !memory.missingInfo(performance: history.snapshot(asOf: .distantFuture)).isEmpty
        let onboarding = needsOnboarding ? ONBOARDING_SECTION : memory.needsSports ? SPORTS_QUESTION_SECTION : ""

        // The web_search bullet renders only while the tool is registered — a
        // ~70B model must never see instructions for a tool it doesn't have.
        let webSearchLine = webSearchEnabled
            ? "\n- `web_search`: look up current real-world info (event dates, registration/ticket availability, results, gear). The query must be self-contained — include event name, year and location from the conversation, never a bare follow-up. Relay the returned sources as markdown links in your reply"
            : ""

        let tissueLoadLine = TissueLoad.isShown
            ? "- `get_tissue_load`: when each muscle group and its tendon is clear for hard work again, what loaded it and which planned sessions load it next. Call it when the athlete asks about a body part's load or freshness, or what they can train today. The app computed these numbers: explain them and offer options, never recalculate them or estimate your own clear date. It says nothing about pain or injury\n"
            : ""

        let longTermCoachLine = longTermCoach != nil
            ? "\n- `ask_long_term_coach`: ONE question to a more experienced coach, at most once per reply, ONLY for building up a season or a block of 4+ weeks, for 6+ weeks without progress, or for the return after 2+ weeks off through injury or illness. Collect the facts with your other tools first: it sees only what you write into the call. NEVER for a single workout, this week or a value you can look up. Its advice never outranks a HARD LIMIT or a tool's numbers, and the season plan still changes only through the ATP tools. Never claim you asked it when the call failed"
            : ""

        return SYSTEM_PROMPT_TEMPLATE
            .replacingOccurrences(of: "{snapshot_time}", with: Self.dateTimeFormatter.string(from: now))
            .replacingOccurrences(of: "{athlete_context}", with: memory.contextSummary(history: history))
            .replacingOccurrences(of: "{pmc_context}", with: pmcContext)
            .replacingOccurrences(of: "{onboarding_section}", with: onboarding)
            .replacingOccurrences(of: "{tissue_load_tool}", with: tissueLoadLine)
            .replacingOccurrences(of: "{tissue_conflict}", with: TissueLoad.isShown ? ", tissue not yet clear" : "")
            .replacingOccurrences(of: "{web_search_tool}", with: webSearchLine)
            .replacingOccurrences(of: "{long_term_coach_tool}", with: longTermCoachLine)
            .replacingOccurrences(of: "{data_source_section}", with: dataSourceSection)
    }

    private var dataSourceSection: String {
        let sources = readSources.map(\.displayName).sorted().joined(separator: " + ")
        var lines = [
            "=== DATA & DEVICES ===",
            "",
            "Reading the athlete's data from: \(sources). Activities and recovery metrics are merged into one history regardless of source.",
        ]
        if readSources.contains(.garmin) {
            lines.append("- Garmin extras available: a settings/metrics resync (sync_user_settings).")
        }
        switch writeTarget {
        case .garmin:
            lines.append("- Planned workouts you create (add_workouts / modify_workout / move_workout / delete_workout) are scheduled to Garmin Connect.")
        case .appleWatch:
            lines.append("- Planned workouts you create (add_workouts / modify_workout / move_workout / delete_workout) are sent to the athlete's Apple Watch (WorkoutKit) to start from the Workout app.")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Backend factory

enum BackendType: String, CaseIterable, Identifiable {
    case appleIntelligence = "Apple Intelligence"
    case lmStudio = "LM Studio"
    case openRouter = "OpenRouter"

    var id: String { rawValue }
    var displayName: String { rawValue }
}

// MARK: - Unavailable backend

/// Stands in for a backend that isn't set up: it sends nothing and answers with the reason.
final class UnavailableBackend: LLMBackend {
    private let reason: CoachBrainError
    let displayName = "No backend configured"
    let modelID = ""
    let supportsTools = false
    let isAvailable = false

    init(reason: CoachBrainError) { self.reason = reason }

    func complete(
        systemPrompt: String,
        turns: [ConversationTurn],
        tools: [ToolDefinition]
    ) async throws -> LLMCompletion {
        throw reason
    }
}

enum CoachBrainError: LocalizedError {
    case noBackend
    case noConsent

    var errorDescription: String? {
        switch self {
        case .noBackend: "No AI backend configured. Please set one up in Settings."
        case .noConsent: "OpenRouter needs your consent to cloud AI first. Give it in Settings, AI Model."
        }
    }
}
