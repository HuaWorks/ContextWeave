import Foundation

public struct TokenRecord: Sendable {
    public let agent: String
    public let session: String
    public let model: String
    public let day: String
    public let input: Int
    public let output: Int
    public let cached: Int
    public let total: Int
}

struct TokenEvent: Equatable {
    let key: String
    let timestamp: Int64
    let model: String
    let input, output, cached, total: Int
    let explicit: Bool
}

struct TokenBatch: Equatable {
    typealias Object = [String: Any]
    var model = ""
    var events: [TokenEvent] = []

    static func count(_ value: Any?) -> Int {
        guard let n = value as? Int, (0...1_000_000_000_000).contains(n) else { return 0 }
        return n
    }

    mutating func add(_ key: String, _ time: Int64?, _ usage: Object, style: String, explicit: Bool = true) {
        let n = Self.count
        let cache = usage["cache"] as? Object
        let cached = n(usage["cached_input_tokens"] ?? usage["cache_read_input_tokens"] ?? usage["cacheReadTokens"] ?? cache?["read"])
        let write = n(usage["cache_creation_input_tokens"] ?? cache?["write"])
        let input = n(usage["input_tokens"] ?? usage["inputTokens"] ?? usage["input"])
            + (["claude","sqlite"].contains(style) ? cached + write : 0)
        let output = n(usage["output_tokens"] ?? usage["outputTokens"] ?? usage["output"])
            + (style == "sqlite" ? n(usage["reasoning"]) : 0)
        let stated = n(usage["total_tokens"] ?? usage["totalTokens"] ?? usage["total"])
        let total = stated > 0 ? stated : input + output
        guard total > 0, !key.isEmpty else { return }
        events.append(TokenEvent(key: key, timestamp: time ?? 0, model: String(model.prefix(160)), input: input,
                                 output: output, cached: cached, total: total, explicit: explicit))
    }

    mutating func consume(_ row: Object, agent: String, index: Int, parse: (Any?) -> Int64?) {
        let type = row["type"] as? String
        switch agent {
        case "codex":
            guard let p = row["payload"] as? Object else { return }
            if type == "session_meta" || type == "turn_context" || type == "token_usage_record" {
                model = p["model"] as? String ?? model
            }
            let direct = type == "token_usage_record"
            guard direct || (type == "event_msg" && p["type"] as? String == "token_count") else { return }
            let info = p["info"] as? Object
            guard let usage = (direct ? p["usage"] : info?["last_token_usage"]) as? Object else { return }
            let running = (direct ? p["thread_token_usage"] : info?["total_token_usage"]) as? Object
            let key = (running?["total_tokens"] as? Int).map { "sum:\($0)" } ?? p["response_id"] as? String ?? "line:\(index)"
            add(key, parse(row["timestamp"]), usage, style: agent, explicit: direct)
        case "claude":
            guard type == "assistant", let message = row["message"] as? Object,
                  let usage = message["usage"] as? Object else { return }
            model = message["model"] as? String ?? ""
            add(message["id"] as? String ?? row["requestId"] as? String ?? "line:\(index)", parse(row["timestamp"]), usage, style: agent)
        case "dsh":
            guard let data = row["data"] as? Object else { return }
            if type == "request/context" { model = data["model"] as? String ?? model }
            guard type == "assistant/message", let usage = data["usage"] as? Object else { return }
            let message = data["message"] as? Object
            add(message?["id"] as? String ?? "seq:\(row["seq"] as? Int ?? index)", parse(row["time"]) ?? row["time"] as? Int64, usage, style: agent)
        default: break
        }
    }
}
