import Foundation

/// Fetches the model list a provider exposes so the user can pick models
/// instead of typing IDs by hand.
public enum ModelProviderModelList {
    public struct FetchError: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }

        init(_ message: String) {
            self.message = message
        }
    }

    /// Models endpoint for a provider. OpenAI-compatible and Anthropic servers
    /// expose `/v1/models`; Gemini exposes `/v1beta/models`.
    public static func endpoint(baseURL: String, format: ModelProviderFormat) -> URL? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard ModelProviderEndpoint.isSafe(base) else { return nil }
        // OpenAI-compatible gateways often carry their own version/path
        // (v1, v4, v1beta/openai, /coding/v1); append only /models there.
        let hasVersion = base.range(
            of: #"/v\d+(?:beta)?(?:/|$)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        switch format {
        case .geminiNative:
            return URL(string: base + (hasVersion ? "/models" : "/v1beta/models"))
        case .anthropic, .openAIChat, .openAIResponses:
            return URL(string: base + (hasVersion ? "/models" : "/v1/models"))
        }
    }

    /// Reads model IDs from an OpenAI-style `data` list or a Gemini-style
    /// `models` list. Gemini names are stripped of their `models/` prefix.
    public static func models(from data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var found: [String] = []
        func add(_ raw: String) {
            var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("models/") { name = String(name.dropFirst("models/".count)) }
            if !name.isEmpty, !found.contains(name) { found.append(name) }
        }
        if let entries = root["data"] as? [[String: Any]] {
            for entry in entries {
                if let id = entry["id"] as? String { add(id) }
            }
        }
        if let entries = root["models"] as? [[String: Any]] {
            for entry in entries {
                if let id = entry["id"] as? String { add(id) }
                else if let name = entry["name"] as? String { add(name) }
            }
        }
        if let entries = root["data"] as? [String] {
            for entry in entries { add(entry) }
        }
        return found
    }

    public static func fetch(baseURL: String, apiKey: String, format: ModelProviderFormat) async throws -> [String] {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = endpoint(baseURL: baseURL, format: format) else {
            throw FetchError("Invalid API endpoint")
        }
        guard !key.isEmpty else { throw FetchError("Missing API key") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        switch format {
        case .anthropic:
            request.addValue(key, forHTTPHeaderField: "x-api-key")
            request.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .geminiNative:
            request.addValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .openAIChat, .openAIResponses:
            request.addValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let session = URLSession(configuration: .ephemeral, delegate: QuotaNoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FetchError("HTTP \(http.statusCode)")
        }
        let list = models(from: data)
        guard !list.isEmpty else { throw FetchError("No models found in the response") }
        return list
    }
}
