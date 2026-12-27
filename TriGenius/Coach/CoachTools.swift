import Foundation

// MARK: - Tool Execution Protocol
// All tool handlers run on the MainActor to allow safe access to CoachMemory.

@MainActor
protocol CoachToolHandler {
    var definitions: [ToolDefinition] { get }
    func execute(name: String, arguments: [String: Any]) async throws -> String
}

/// Arguments a tool can't work with. Thrown, so the model reads what to correct
/// instead of an answer to another question.
struct ToolInputError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension [String: Any] {
    /// The day under `key`, nil when the argument is absent.
    func day(_ key: String) throws -> Date? {
        guard let value = self[key], !(value is NSNull) else { return nil }
        guard let day = (value as? String).flatMap(DateFormatter.ymd.date(from:)) else {
            throw ToolInputError(message: "\(key) must be a YYYY-MM-DD date.")
        }
        return day
    }

    /// The days under `start_date` and `end_date`, or the defaults for those absent.
    func days(start defaultStart: (_ end: Date) -> Date, end defaultEnd: Date = .now) throws -> (start: Date, end: Date) {
        let end = try day("end_date") ?? defaultEnd
        let start = try day("start_date") ?? defaultStart(end)
        guard start <= end else { throw ToolInputError(message: "start_date must be on or before end_date.") }
        return (start, end)
    }
}

// MARK: - Tool Registry

@MainActor
final class CoachToolRegistry {
    private var handlers: [String: any CoachToolHandler] = [:]
    private(set) var allDefinitions: [ToolDefinition] = []

    func register(_ handler: some CoachToolHandler) {
        for def in handler.definitions {
            handlers[def.name] = handler
        }
        allDefinitions.append(contentsOf: handler.definitions)
    }

    func execute(name: String, arguments: [String: Any]) async throws -> String {
        guard let handler = handlers[name] else {
            return "Error: Unknown tool '\(name)'"
        }
        return try await handler.execute(name: name, arguments: arguments)
    }
}
