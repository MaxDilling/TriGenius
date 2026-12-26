import Foundation

// MARK: - OpenAI-compatible Backend
//
// One client for every backend that speaks the OpenAI chat-completions wire
// protocol (`POST {baseURL}/chat/completions`): a local LM Studio server and the
// hosted OpenRouter gateway today. Stateless and CoachBrain-driven: CoachBrain
// owns the transcript and the tool-call loop.
//
// What varies between providers is only the envelope — base URL, an optional
// `Bearer` API key (LM Studio runs locally and needs none; OpenRouter does), a
// few extra headers, and a sensible timeout — so those are init parameters and
// the request/response plumbing is shared.
//
// Tool-call plumbing: the OpenAI schema matches tool results to calls by an
// opaque `tool_call_id`. We stash the id the server returns in
// `ToolCallRecord.thoughtSignature` (its purpose: a backend token echoed back on
// the next turn) and re-pair it with the matching `ToolResultRecord` by position,
// since CoachBrain appends results in the same order as the calls.

final class OpenAICompatibleBackend: LLMBackend {
    static let openRouterBaseURL = "https://openrouter.ai/api/v1"

    /// OpenRouter attribution. `HTTP-Referer` is required — its URL is the app's
    /// identity in OpenRouter's dashboard; without it no app page is created and
    /// `X-Title` (the display name) is ignored. OpenRouter has no version field,
    /// so the app version rides along in `User-Agent` (`TriGenius/1.2 (34)`).
    static var openRouterHeaders: [String: String] {
        var userAgent = "TriGenius"
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            userAgent += "/\(version)"
        }
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            userAgent += " (\(build))"
        }
        return [
            "HTTP-Referer": "https://github.com/MaxDilling/TriGenius",
            "X-Title": "TriGenius",
            "User-Agent": userAgent,
        ]
    }

    let displayName: String
    let supportsTools = true
    let isAvailable = true

    private let baseURL: String
    private let apiKey: String?
    private let extraHeaders: [String: String]
    private let timeout: TimeInterval
    private let webSearch: Bool
    let reasoningEffort: String?
    private(set) var model: String
    var modelID: String { model }

    /// `baseURL` must include the API version suffix the provider serves under
    /// (`/v1`). `apiKey` is nil for keyless local servers. `extraHeaders` carries
    /// provider-specific niceties (e.g. OpenRouter's `X-Title`). `webSearch`
    /// attaches OpenRouter's `web` plugin (billed per search; OpenRouter-only) —
    /// set only by the `web_search` tool's nested one-shot call, never on the
    /// coach conversation itself. `reasoningEffort` is sent as OpenRouter's
    /// `reasoning.effort`; nil omits the field.
    init(
        displayName: String,
        baseURL: String,
        apiKey: String? = nil,
        extraHeaders: [String: String] = [:],
        model: String,
        reasoningEffort: String? = nil,
        webSearch: Bool = false,
        timeout: TimeInterval = 180
    ) {
        self.displayName = displayName
        // Trim a trailing slash so endpoint joins are predictable.
        self.baseURL = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        self.apiKey = apiKey
        self.extraHeaders = extraHeaders
        self.timeout = timeout
        self.webSearch = webSearch
        self.reasoningEffort = reasoningEffort
        self.model = model.isEmpty ? "local-model" : model
    }

    func complete(
        systemPrompt: String,
        turns: [ConversationTurn],
        tools: [ToolDefinition]
    ) async throws -> LLMCompletion {
        let request = try makeRequest(
            streaming: false,
            systemPrompt: systemPrompt,
            turns: turns,
            tools: tools
        )

        let (data, response) = try await URLSession.shared.data(for: request)

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let bodyStr = String(data: data, encoding: .utf8) ?? "no body"
            throw OpenAICompatibleError.apiError(backend: displayName, statusCode: http.statusCode, body: bodyStr)
        }

        return try parseResponse(data: data)
    }

    func completeStreaming(
        systemPrompt: String,
        turns: [ConversationTurn],
        tools: [ToolDefinition]
    ) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeRequest(
                        streaming: true,
                        systemPrompt: systemPrompt,
                        turns: turns,
                        tools: tools
                    )

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)

                    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                        var bodyStr = ""
                        for try await line in bytes.lines { bodyStr += line }
                        throw OpenAICompatibleError.apiError(
                            backend: displayName,
                            statusCode: http.statusCode,
                            body: bodyStr.isEmpty ? "no body" : bodyStr
                        )
                    }

                    var fullText = ""
                    var citations: [WebCitation] = []
                    var cost: Double?
                    // Tool calls stream in fragments keyed by `index`; accumulate
                    // name + argument-string deltas until the stream ends.
                    var toolAccum: [Int: StreamingToolCall] = [:]

                    // OpenAI SSE: each event is a line `data: {<chunk>}`, ending
                    // with the sentinel `data: [DONE]`.
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst("data:".count)
                            .trimmingCharacters(in: .whitespaces)
                        guard !payload.isEmpty else { continue }
                        if payload == "[DONE]" { break }
                        guard let data = payload.data(using: .utf8) else { continue }

                        let delta = Self.parseStreamDelta(from: data)
                        if let reported = delta.cost { cost = reported }
                        if let error = delta.error {
                            // The call failed, but what it cost up to here still counts.
                            if cost != nil { continuation.yield(.completed(LLMCompletion(text: nil, toolCalls: [], cost: cost))) }
                            throw OpenAICompatibleError.apiError(backend: displayName, statusCode: error.code, body: error.message)
                        }
                        for citation in delta.citations where !citations.contains(where: { $0.url == citation.url }) {
                            citations.append(citation)
                        }
                        if let reasoning = delta.reasoning, !reasoning.isEmpty {
                            continuation.yield(.reasoning(reasoning))
                        }
                        if let text = delta.text, !text.isEmpty {
                            fullText += text
                            continuation.yield(.text(text))
                        }
                        for fragment in delta.toolFragments {
                            var entry = toolAccum[fragment.index] ?? StreamingToolCall()
                            if let id = fragment.id { entry.id = id }
                            if let name = fragment.name { entry.name = name }
                            if let args = fragment.argumentsDelta { entry.arguments += args }
                            toolAccum[fragment.index] = entry
                        }
                    }

                    let toolCalls = Self.finalize(toolAccum)
                    continuation.yield(.completed(LLMCompletion(
                        text: fullText.isEmpty ? nil : fullText,
                        toolCalls: toolCalls,
                        webCitations: citations,
                        cost: cost
                    )))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Request building

    private func makeRequest(
        streaming: Bool,
        systemPrompt: String,
        turns: [ConversationTurn],
        tools: [ToolDefinition]
    ) throws -> URLRequest {
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw OpenAICompatibleError.invalidURL(backend: displayName)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        for (field, value) in extraHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.timeoutInterval = timeout

        var messages: [[String: Any]] = [["role": "system", "content": systemPrompt]]
        messages.append(contentsOf: openAIMessages(from: turns))

        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": streaming
        ]

        if !tools.isEmpty {
            body["tools"] = tools.map(\.openAIDict)
        }

        if let reasoningEffort {
            body["reasoning"] = ["effort": reasoningEffort]
        }

        if webSearch {
            // `max_results` kept low to keep the summarizer's prompt lean —
            // Exa bills per request, not per result.
            body["plugins"] = [["id": "web", "max_results": 5]]
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    // MARK: - Encoding helpers

    /// Maps our conversation model onto OpenAI chat messages. Each assistant
    /// tool-call message needs an `id`; the following `tool` messages must echo it
    /// back as `tool_call_id`. We re-pair them by order using a FIFO queue, since
    /// CoachBrain appends tool results in the same order as the calls.
    private func openAIMessages(from turns: [ConversationTurn]) -> [[String: Any]] {
        var messages: [[String: Any]] = []
        var pendingCallIDs: [String] = []
        var fallbackCounter = 0

        for turn in turns {
            let texts = turn.parts.compactMap { part -> String? in
                if case .text(let t) = part { return t }
                return nil
            }
            let toolCalls = turn.parts.compactMap { part -> ToolCallRecord? in
                if case .toolCall(let c) = part { return c }
                return nil
            }
            let toolResults = turn.parts.compactMap { part -> ToolResultRecord? in
                if case .toolResult(let r) = part { return r }
                return nil
            }

            if !toolCalls.isEmpty {
                // Assistant turn issuing tool calls.
                var message: [String: Any] = ["role": "assistant"]
                // OpenAI requires `content` present; text is usually empty here.
                message["content"] = texts.joined()
                message["tool_calls"] = toolCalls.map { call -> [String: Any] in
                    let id: String
                    if let signature = call.thoughtSignature, !signature.isEmpty {
                        id = signature
                    } else {
                        fallbackCounter += 1
                        id = "call_\(fallbackCounter)"
                    }
                    pendingCallIDs.append(id)
                    let argsJSON = (try? JSONSerialization.data(withJSONObject: call.arguments, options: [.sortedKeys]))
                        .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    return [
                        "id": id,
                        "type": "function",
                        "function": ["name": call.name, "arguments": argsJSON]
                    ]
                }
                messages.append(message)
            } else if !toolResults.isEmpty {
                // Tool results — one `tool` message each, paired to a pending id.
                for result in toolResults {
                    let id = pendingCallIDs.isEmpty ? "" : pendingCallIDs.removeFirst()
                    messages.append([
                        "role": "tool",
                        "tool_call_id": id,
                        "content": result.result
                    ])
                }
            } else {
                // Plain text turn.
                let role = turn.role == .user ? "user" : "assistant"
                messages.append(["role": role, "content": texts.joined()])
            }
        }

        return messages
    }

    // MARK: - Decoding helpers

    private func parseResponse(data: Data) throws -> LLMCompletion {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let error = Self.providerError(in: json) {
            throw OpenAICompatibleError.apiError(backend: displayName, statusCode: error.code, body: error.message)
        }
        guard
            let json,
            let choices = json["choices"] as? [[String: Any]],
            let first = choices.first,
            let message = first["message"] as? [String: Any]
        else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw OpenAICompatibleError.invalidResponse(backend: displayName, raw: raw)
        }

        let text = message["content"] as? String
        var toolCalls: [ToolCallRecord] = []

        if let rawCalls = message["tool_calls"] as? [[String: Any]] {
            for raw in rawCalls {
                guard
                    let function = raw["function"] as? [String: Any],
                    let name = function["name"] as? String
                else { continue }
                let argsString = function["arguments"] as? String ?? "{}"
                let args = Self.parseArguments(argsString)
                let id = raw["id"] as? String
                toolCalls.append(ToolCallRecord(name: name, arguments: args, thoughtSignature: id))
            }
        }

        return LLMCompletion(
            text: (text?.isEmpty ?? true) ? nil : text,
            toolCalls: toolCalls,
            webCitations: Self.parseCitations(message["annotations"]),
            cost: Self.cost(ofUsage: json["usage"])
        )
    }

    /// A provider failure OpenRouter reports after it has answered with status 200: on the
    /// chunk or body itself, or on the choice whose text it cut off.
    private static func providerError(in json: [String: Any]?) -> (code: Int, message: String)? {
        let choice = (json?["choices"] as? [[String: Any]])?.first
        guard let error = (json?["error"] ?? choice?["error"]) as? [String: Any] else { return nil }
        return (error["code"] as? Int ?? 200, error["message"] as? String ?? "The reply was cut off.")
    }

    /// The cost OpenRouter reports in `usage`, in US dollars; LM Studio's `usage` has none.
    /// On the athlete's own provider key `cost` is OpenRouter's fee alone, and the provider
    /// bills the inference separately.
    static func cost(ofUsage usage: Any?) -> Double? {
        guard let usage = usage as? [String: Any], let cost = usage["cost"] as? Double else { return nil }
        guard usage["is_byok"] as? Bool == true else { return cost }
        let details = usage["cost_details"] as? [String: Any]
        guard let upstream = details?["upstream_inference_cost"] as? Double else { return nil }
        return cost + upstream
    }

    /// Web-search results (the `web` plugin or an `:online` model) arrive as
    /// `url_citation` annotations on the message / stream delta.
    private static func parseCitations(_ annotations: Any?) -> [WebCitation] {
        guard let annotations = annotations as? [[String: Any]] else { return [] }
        return annotations.compactMap { raw in
            guard raw["type"] as? String == "url_citation",
                  let citation = raw["url_citation"] as? [String: Any],
                  let url = citation["url"] as? String
            else { return nil }
            return WebCitation(title: citation["title"] as? String, url: url)
        }
    }

    /// One streaming SSE chunk decoded into a text delta and any tool-call
    /// fragments (`choices[0].delta`), plus the cost, which only the last chunk carries.
    private static func parseStreamDelta(from data: Data) -> StreamDelta {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let cost = cost(ofUsage: json?["usage"])
        let error = providerError(in: json)
        guard
            let choices = json?["choices"] as? [[String: Any]],
            let first = choices.first,
            let delta = first["delta"] as? [String: Any]
        else {
            return StreamDelta(text: nil, reasoning: nil, toolFragments: [], citations: [], cost: cost, error: error)
        }

        let text = delta["content"] as? String
        var fragments: [ToolFragment] = []

        if let rawCalls = delta["tool_calls"] as? [[String: Any]] {
            for raw in rawCalls {
                let index = raw["index"] as? Int ?? 0
                let id = raw["id"] as? String
                let function = raw["function"] as? [String: Any]
                fragments.append(ToolFragment(
                    index: index,
                    id: id,
                    name: function?["name"] as? String,
                    argumentsDelta: function?["arguments"] as? String
                ))
            }
        }

        return StreamDelta(
            text: text,
            reasoning: delta["reasoning"] as? String,
            toolFragments: fragments,
            citations: parseCitations(delta["annotations"]),
            cost: cost,
            error: error
        )
    }

    private static func finalize(_ accum: [Int: StreamingToolCall]) -> [ToolCallRecord] {
        accum.sorted { $0.key < $1.key }.compactMap { _, call in
            guard let name = call.name else { return nil }
            let args = parseArguments(call.arguments)
            return ToolCallRecord(name: name, arguments: args, thoughtSignature: call.id)
        }
    }

    /// Tool arguments arrive as a JSON *string*; decode to a dictionary.
    private static func parseArguments(_ string: String) -> [String: Any] {
        guard
            let data = string.data(using: .utf8),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return dict
    }
}

// MARK: - Streaming accumulation

private struct StreamDelta {
    let text: String?
    let reasoning: String?
    let toolFragments: [ToolFragment]
    let citations: [WebCitation]
    let cost: Double?
    let error: (code: Int, message: String)?
}

private struct ToolFragment {
    let index: Int
    let id: String?
    let name: String?
    let argumentsDelta: String?
}

private struct StreamingToolCall {
    var id: String?
    var name: String?
    var arguments: String = ""
}

// MARK: - Errors

enum OpenAICompatibleError: LocalizedError {
    case invalidURL(backend: String)
    case apiError(backend: String, statusCode: Int, body: String)
    case invalidResponse(backend: String, raw: String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let backend):
            return "Invalid \(backend) server URL."
        case .apiError(let backend, let code, let body):
            return "\(backend) error \(code): \(body)"
        case .invalidResponse(let backend, let raw):
            return "Invalid response from \(backend): \(raw.prefix(200))"
        }
    }
}
