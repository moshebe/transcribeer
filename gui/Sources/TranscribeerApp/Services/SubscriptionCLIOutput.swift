import Foundation

/// Reads the JSON lines a subscription tool prints in non-interactive mode.
///
/// One parser handles one run: it remembers whether text already arrived, so
/// a final message is not emitted twice.
struct SubscriptionCLIOutputParser {
    enum Event: Equatable {
        case text(String)
        case completed(TokenUsage?)
        case failure(String)
    }

    let tool: SubscriptionCLI
    private var emittedText = false
    /// Codex sends whole messages. With more than one, the earlier ones are
    /// notes about its work; only the last is the reply.
    private var pendingCodexMessage: String?

    init(tool: SubscriptionCLI) {
        self.tool = tool
    }

    /// Events of one output line. Lines that carry nothing for a summary
    /// (status updates, reasoning, rate-limit notes) give no event.
    mutating func parse(line: String) -> [Event] {
        guard
            let data = line.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = object["type"] as? String
        else { return [] }

        switch tool {
        case .claude: return parseClaude(type: type, object: object)
        case .codex: return parseCodex(type: type, object: object)
        }
    }

    /// Events still held back when the output ends.
    mutating func finish() -> [Event] {
        guard let text = pendingCodexMessage else { return [] }
        pendingCodexMessage = nil
        emittedText = true
        return [.text(text)]
    }

    // MARK: - Claude Code (`--output-format stream-json`)

    private mutating func parseClaude(type: String, object: [String: Any]) -> [Event] {
        switch type {
        case "stream_event":
            guard
                let event = object["event"] as? [String: Any],
                event["type"] as? String == "content_block_delta",
                let delta = event["delta"] as? [String: Any],
                delta["type"] as? String == "text_delta",
                let text = delta["text"] as? String,
                !text.isEmpty
            else { return [] }
            emittedText = true
            return [.text(text)]
        case "result":
            let reply = object["result"] as? String ?? ""
            if object["is_error"] as? Bool == true {
                return [.failure(reply.isEmpty ? "the request failed." : reply)]
            }
            var events: [Event] = []
            // A version that sends no partial messages still gives the whole reply here.
            if !emittedText, !reply.isEmpty {
                emittedText = true
                events.append(.text(reply))
            }
            events.append(.completed(Self.claudeUsage(object["usage"] as? [String: Any])))
            return events
        default:
            return []
        }
    }

    private static func claudeUsage(_ usage: [String: Any]?) -> TokenUsage? {
        guard let usage, let output = usage["output_tokens"] as? Int else { return nil }
        let input = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
            .compactMap { usage[$0] as? Int }
            .reduce(0, +)
        return TokenUsage(inputTokens: input, outputTokens: output)
    }

    // MARK: - Codex (`exec --json`)

    private mutating func parseCodex(type: String, object: [String: Any]) -> [Event] {
        switch type {
        case "item.completed":
            guard
                let item = object["item"] as? [String: Any],
                item["type"] as? String == "agent_message",
                let text = item["text"] as? String,
                !text.isEmpty
            else { return [] }
            pendingCodexMessage = text
            return []
        case "turn.completed":
            return finish() + [.completed(Self.codexUsage(object["usage"] as? [String: Any]))]
        case "turn.failed":
            let error = object["error"] as? [String: Any]
            return [.failure(error?["message"] as? String ?? "the request failed.")]
        case "error":
            return [.failure(object["message"] as? String ?? "the request failed.")]
        default:
            return []
        }
    }

    private static func codexUsage(_ usage: [String: Any]?) -> TokenUsage? {
        guard
            let usage,
            let input = usage["input_tokens"] as? Int,
            let output = usage["output_tokens"] as? Int
        else { return nil }
        return TokenUsage(inputTokens: input, outputTokens: output)
    }
}
