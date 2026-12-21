import Foundation

enum AgyStreamEvent: Equatable, Sendable {
    case initialized(conversationID: String)
    case textDelta(String, conversationID: String?)
    case completed(response: String, conversationID: String?, durationSeconds: Double?)
    case failed(message: String)
    case ignored
}

enum AgyStreamParser {
    static func parseLine(_ rawLine: String) -> AgyStreamEvent {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else {
            return .ignored
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let eventType = json["event"] as? String
        else {
            return .ignored
        }

        switch eventType {
        case "init":
            if let conversationID = json["conversation_id"] as? String, !conversationID.isEmpty {
                return .initialized(conversationID: conversationID)
            }
            return .ignored

        case "step_update":
            guard let update = json["step_update"] as? [String: Any],
                let stepType = update["step_type"] as? String,
                stepType == "agent_response",
                let delta = update["text_delta"] as? String,
                !delta.isEmpty
            else {
                return .ignored
            }
            let conversationID = update["conversation_id"] as? String
            return .textDelta(delta, conversationID: conversationID)

        case "result":
            guard let result = json["result"] as? [String: Any] else {
                return .ignored
            }
            let status = (result["status"] as? String ?? "").uppercased()
            let conversationID = result["conversation_id"] as? String
            let duration = result["duration_seconds"] as? Double
            if status == "ERROR" {
                let errMsg = (result["error"] as? String ?? "알 수 없는 오류가 발생했습니다.")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return .failed(message: errMsg)
            }
            let response = result["response"] as? String ?? ""
            return .completed(response: response, conversationID: conversationID, durationSeconds: duration)

        default:
            return .ignored
        }
    }
}

/// Strips a leading router badge line (e.g. `[추론 수준: ...]` or `> [Finance] ...`)
/// cleanly during real-time token streaming without dropping normal content.
struct ResponseBadgeFilter: Sendable {
    private static let badgePrefixes: [String] = [
        "[추론 수준:",
        "> [Finance]",
        "[Finance]",
    ]

    private let enabled: Bool
    private var resolvedPrefix = false
    private var pendingBuffer = ""

    init(enabled: Bool = true) {
        self.enabled = enabled
    }

    mutating func append(_ chunk: String) -> String {
        guard enabled else {
            return chunk
        }
        if resolvedPrefix {
            return chunk
        }

        pendingBuffer.append(chunk)
        let leadingTrimmed = dropLeadingNewlines(pendingBuffer)

        if leadingTrimmed.isEmpty {
            return ""
        }

        // Check whether the buffered prefix could still match any badge prefix.
        let exactBadgeMatch = Self.badgePrefixes.contains { leadingTrimmed.hasPrefix($0) }
        if exactBadgeMatch {
            if let newlineIdx = leadingTrimmed.firstIndex(of: "\n") {
                resolvedPrefix = true
                let afterLine = String(leadingTrimmed[leadingTrimmed.index(after: newlineIdx)...])
                pendingBuffer = ""
                return dropLeadingNewlines(afterLine)
            }
            // Wait until the badge line finishes.
            return ""
        }

        let couldStillMatch = Self.badgePrefixes.contains { $0.hasPrefix(leadingTrimmed) }
        if couldStillMatch {
            return ""
        }

        // Confirmed not a badge; flush immediately.
        resolvedPrefix = true
        let output = pendingBuffer
        pendingBuffer = ""
        return output
    }

    mutating func finish() -> String {
        guard enabled, !resolvedPrefix else {
            return ""
        }
        resolvedPrefix = true
        let remaining = pendingBuffer
        pendingBuffer = ""
        let trimmed = dropLeadingNewlines(remaining)
        if Self.badgePrefixes.contains(where: { trimmed.hasPrefix($0) }) {
            return ""
        }
        return remaining
    }

    static func cleanFullResponse(_ text: String, enabled: Bool = true) -> String {
        var filter = ResponseBadgeFilter(enabled: enabled)
        let first = filter.append(text)
        let tail = filter.finish()
        return (first + tail).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func dropLeadingNewlines(_ text: String) -> String {
        var idx = text.startIndex
        while idx < text.endIndex, text[idx] == "\n" || text[idx] == "\r" {
            idx = text.index(after: idx)
        }
        return String(text[idx...])
    }
}

enum PromptBuilder {
    static func build(question: String, systemGuidance: String, isFollowUp: Bool) -> String {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isFollowUp else {
            return trimmedQuestion
        }
        let guidance = systemGuidance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !guidance.isEmpty else {
            return trimmedQuestion
        }
        return """
            [System Instructions]
            \(guidance)
            Answer directly without running tools or inspecting files.

            [Question]
            \(trimmedQuestion)
            """
    }

    /// For engines without server-side threads (Claude Code, Codex): earlier turns go inline.
    static func withHistory(question: String, previousExchanges: [QAExchange]) -> String {
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let turns = previousExchanges.compactMap { item -> String? in
            let answer = item.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard item.errorMessage == nil, !answer.isEmpty else {
                return nil
            }
            return "Q: \(item.question)\nA: \(answer)"
        }
        guard !turns.isEmpty else {
            return trimmedQuestion
        }
        return """
            [Earlier conversation]
            \(turns.joined(separator: "\n\n"))

            [Question]
            \(trimmedQuestion)
            """
    }
}
