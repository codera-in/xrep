import Foundation

/// The app names a Claude family ("haiku" or "sonnet"), never a version: a versioned ID breaks when
/// Anthropic retires it (claude-sonnet-4-5, Nov 30 2026). The newest model of the family is looked
/// up from Anthropic's model list and kept for a day.
public enum ClaudeFamily: String, Sendable, CaseIterable {
    case haiku, sonnet

    /// Used when the model list can't be read.
    public var fallbackId: String {
        switch self {
        case .haiku: return "claude-haiku-5-5"
        case .sonnet: return "claude-sonnet-5-5"
        }
    }
}

public enum ClaudeModels {
    public static let listURL = URL(string: "https://api.anthropic.com/v1/models?limit=100")!
    public static let cacheSeconds: TimeInterval = 86_400

    /// The family a stored setting or a request names: "sonnet", "claude-sonnet-4-5" → sonnet; anything else → haiku.
    public static func family(of model: String) -> ClaudeFamily {
        model.lowercased().contains("sonnet") ? .sonnet : .haiku
    }

    /// True when a request names a family the app allows (the extension proxy checks this).
    public static func isAllowed(_ model: String) -> Bool {
        let m = model.lowercased()
        return m.contains("haiku") || m.contains("sonnet")
    }

    private actor Cache {
        var ids: [ClaudeFamily: (id: String, at: Date)] = [:]
        func get(_ f: ClaudeFamily, now: Date) -> String? {
            guard let hit = ids[f], now.timeIntervalSince(hit.at) < ClaudeModels.cacheSeconds else { return nil }
            return hit.id
        }
        func set(_ f: ClaudeFamily, _ id: String, now: Date) { ids[f] = (id, now) }
        func forget(_ f: ClaudeFamily) { ids[f] = nil }
    }
    private static let cache = Cache()

    /// The newest model ID of the family `model` names.
    public static func resolve(_ model: String, apiKey: String, session: URLSession = .shared, now: Date = Date()) async -> String {
        let f = family(of: model)
        if let id = await cache.get(f, now: now) { return id }
        let id = await newest(f, apiKey: apiKey, session: session) ?? f.fallbackId
        await cache.set(f, id, now: now)
        return id
    }

    /// After a "model not found", look the family up again on the next call.
    public static func forget(_ model: String) async { await cache.forget(family(of: model)) }

    /// Sampling settings the proxy strips: the current models answer 400 to non-default values.
    public static let droppedSamplingKeys = ["temperature", "top_p", "top_k"]

    /// Anthropic's error message from an error body, e.g. "temperature: not supported".
    public static func errorMessage(_ data: Data) -> String? {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let msg = (json?["error"] as? [String: Any])?["message"] as? String else { return nil }
        return String(msg.prefix(200))
    }

    /// Picks the newest ID of the family from a /v1/models reply (newest `created_at` first).
    public static func pickNewest(_ data: Data, family f: ClaudeFamily) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else { return nil }
        let matches = list.compactMap { m -> (id: String, created: String)? in
            guard let id = m["id"] as? String, id.hasPrefix("claude-\(f.rawValue)-") else { return nil }
            return (id, m["created_at"] as? String ?? "")
        }
        // ISO-8601 dates sort as text; the list's own order breaks ties.
        return matches.enumerated().max { a, b in
            a.element.created != b.element.created ? a.element.created < b.element.created : a.offset > b.offset
        }?.element.id
    }

    private static func newest(_ f: ClaudeFamily, apiKey: String, session: URLSession) async -> String? {
        var req = URLRequest(url: listURL)
        req.timeoutInterval = 15
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return pickNewest(data, family: f)
    }

    /// Thinking off for short writing, so it doesn't use up max_tokens. Current Haiku takes
    /// "disabled"; current Sonnet refuses that and takes "between_tools". Claude 4 models think
    /// only when asked, so nothing is sent for them.
    public static func thinkingOff(for id: String) -> [String: Any]? {
        if id.contains("-4-") || id.hasSuffix("-4") { return nil }
        return family(of: id) == .sonnet ? ["type": "between_tools"] : ["type": "disabled"]
    }
}
