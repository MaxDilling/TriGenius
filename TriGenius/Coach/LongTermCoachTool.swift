import Foundation

// MARK: - Long-term coach tool
//
// The coach asks a stronger model (Settings → AI Model → Plan model) one question about the
// coming months: a nested one-shot call without tools, like `WebSearchToolHandler`'s. It gets
// what the coach writes into the fields and the HARD LIMITS the app adds, never the chat or
// the coach's prompt. The answer is advice: the coach replies, and the season plan changes
// only through the ATP tools. `CoachBrain` registers it only where there is a plan model and
// the chat isn't already running on it.

/// What the long-term coach was asked for one reply, and what it said.
struct LongTermAdvice: Equatable, Identifiable {
    let question: String
    /// Everything else it was sent.
    let facts: String
    let answer: String
    let model: String

    var id: String { question + answer }

    init(question: String, facts: String, answer: String, model: String) {
        self.question = question; self.facts = facts; self.answer = answer; self.model = model
    }

    init?(from d: [String: Any]) {
        guard let question = d["question"] as? String, let facts = d["facts"] as? String,
              let answer = d["answer"] as? String, let model = d["model"] as? String else { return nil }
        self.init(question: question, facts: facts, answer: answer, model: model)
    }

    func toDict() -> [String: Any] { ["question": question, "facts": facts, "answer": answer, "model": model] }
}

@MainActor
final class LongTermCoachToolHandler: CoachToolHandler {
    static let toolName = "ask_long_term_coach"
    /// Together, in characters: the question stays cheap only while it is short.
    static let maxInput = 4000

    private let memory: CoachMemory
    private let backend: LLMBackend
    /// Takes the reply's one question; false once it is gone.
    private let claim: () -> Bool
    private let onCompletion: (LLMCompletion, LongTermAdvice?) -> Void

    init(memory: CoachMemory, backend: LLMBackend, claim: @escaping () -> Bool,
         onCompletion: @escaping (LLMCompletion, LongTermAdvice?) -> Void) {
        self.memory = memory
        self.backend = backend
        self.claim = claim
        self.onCompletion = onCompletion
    }

    /// The fields after the question, with the heading each gets in the request.
    private static let facts: [(key: String, heading: String, description: String)] = [
        ("goal", "GOAL", "The goal event with its date, distance, priority and target time, and how many weeks are left. Without an event: the goal in the athlete's words. From get_atp and the athlete context."),
        ("current_form", "CURRENT FORM", "Endurance CTL, ATL and TSB (the total too when the season plan counts strength), and the thresholds that matter for the question, each with its value 3 months ago, e.g. \"endurance CTL 52, ATL 60, TSB -8; FTP 245 W (was 243); LT pace 4:35/km (was 4:36)\"."),
        ("recent_training", "RECENT TRAINING", "Hours, TSS and sessions per week and sport over the last 6 to 12 weeks, the longest sessions, how much of it was hard, and the hours available per week."),
        ("background", "BACKGROUND", "What makes this case special: since when there is no progress and what was already tried; or what the injury or illness was, how long the break lasted and what is possible now without pain; or the current ATP phase and weekly TSS."),
    ]

    var definitions: [ToolDefinition] {
        var properties: [String: Any] = [
            "question": ["type": "string", "description": "ONE precise question in English, e.g. \"How should the 20 weeks to a first Ironman 70.3 be divided when only 7 hours a week are possible?\""]
        ]
        for fact in Self.facts { properties[fact.key] = ["type": "string", "description": fact.description] }
        return [
            ToolDefinition(
                name: Self.toolName,
                description: """
                Ask a more experienced coach, who thinks in months, ONE question. It costs the athlete money, so at most one call per reply.
                CALL IT ONLY when the athlete asks about one of these three:
                1. Building up a season, or a block of 4 weeks or more, towards a goal.
                2. No progress for 6 weeks or more although they trained.
                3. Coming back after a break of 2 weeks or more because of injury or illness.
                NEVER call it for: this week's sessions, one workout, a pace or zone, a value another tool returns, how the athlete feels today, gear, or anything you can answer from read_knowledge.
                BEFORE you call it, collect the facts with get_atp, get_training_load, get_workouts and get_metric_history. The other coach sees ONLY what you write into these fields: not the chat, not the athlete context, no data. Write real numbers with units and dates, never guess one, and write "unknown" for what you don't have. Keep it short, together under 3000 characters. Leave out the athlete's name. The app adds today's date and the HARD LIMITS itself.
                The answer is advice to you. You decide, and you answer the athlete in your own words.
                """,
                parameters: ["type": "object", "properties": properties, "required": ["question"] + Self.facts.map(\.key)]
            )
        ]
    }

    static let systemPrompt = """
    You are a senior endurance coach for triathlon, running, cycling and swimming. You think in months. A colleague coaches an athlete day by day and asks you ONE question. You cannot ask back.

    RULES
    - Answer exactly the question, from the facts you are given. Never invent a number. If a missing fact would change your answer, name it in one sentence.
    - HARD LIMITS are binding: never recommend anything against them.
    - Stay within the hours the athlete has. If the goal is not realistic, say so and name what is.
    - Give blocks of weeks with one focus each, and ranges instead of exact values. No single workouts and no table of weekly numbers: the colleague's app calculates the weekly load from the races, the average weekly TSS or the target CTL, the ramp rate and the recovery cycle. If one of these should change, say which and to what.
    - Raise volume OR intensity, never both at once. After an injury or illness, pain-free frequency comes before volume, and volume before intensity.
    - Never diagnose. Suspected stress fracture, signs of REDs, cardiac symptoms, or pain that stays or grows: say that a sports physician comes first.

    FORMAT: English Markdown, at most 250 words, exactly these four parts, no greeting and no closing:
    **Recommendation** two or three sentences
    **Why** at most three bullets
    **Next steps** at most four bullets, each with its weeks
    **Watch for** at most two bullets: the sign that the plan has to change
    """

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        func text(_ key: String) -> String {
            (arguments[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let question = text("question")
        let missing = (["question"] + Self.facts.map(\.key)).filter { text($0).isEmpty }
        guard missing.isEmpty else {
            return "Error: not asked, \(missing.joined(separator: ", ")) missing. Fill every field, with \"unknown\" where you have no data, and call again."
        }
        let written = question.count + Self.facts.reduce(0) { $0 + text($1.key).count }
        guard written <= Self.maxInput else {
            return "Error: not asked, \(written) characters are too long. Keep all fields together under \(Self.maxInput - 1000) characters and call again."
        }
        guard claim() else {
            return "Error: not asked. The long-term coach takes one question per reply, and this reply has used it. Answer the athlete now with what you have."
        }

        let limits = memory.hardLimitLines(tagged: false)
        let facts = (["TODAY: \(DateFormatter.ymd.string(from: .now))"]
            + Self.facts.map { "\($0.heading): \(text($0.key))" }
            + ["HARD LIMITS (binding): " + (limits.isEmpty ? "none on record" : "\n" + limits.map { "- \($0)" }.joined(separator: "\n"))])
            .joined(separator: "\n\n")
        let failure: String
        do {
            let completion = try await backend.complete(
                systemPrompt: Self.systemPrompt, turns: [.user("QUESTION: \(question)\n\n\(facts)")], tools: [])
            let answer = completion.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let advice = answer.isEmpty ? nil : LongTermAdvice(question: question, facts: facts, answer: answer, model: backend.modelID)
            onCompletion(completion, advice)
            if advice != nil {
                return String(compactJSON: [
                    "advice": answer,
                    "how_to_use": "Advice for you, not for the athlete to read. Check it against the HARD LIMITS and the data, then answer in your own words. Nothing is planned yet: change the season plan only with the ATP tools, after the athlete agreed."
                ])
            }
            failure = "it sent an empty answer"
        } catch {
            failure = error.localizedDescription
        }
        return "Error: the long-term coach did not answer (\(failure)). Answer the question yourself from the data and read_knowledge, and do NOT say or suggest that you asked or consulted anyone."
    }
}
