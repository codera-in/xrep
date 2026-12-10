import Foundation

public struct ClaudeResponse: Sendable {
    public let text: String
    public let inputTokens: Int
    public let outputTokens: Int
}

public enum ClaudeService {
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    public static func estimateAnthropicUsd(model: String, inputTokens: Int, outputTokens: Int) -> Double {
        let lower = model.lowercased()
        let (inPerM, outPerM): (Double, Double) = lower.contains("sonnet") ? (3.0, 15.0) : (0.80, 4.0)
        return (Double(inputTokens) / 1_000_000.0) * inPerM + (Double(outputTokens) / 1_000_000.0) * outPerM
    }

    public static func callText(
        apiKey: String,
        model: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 900,
        session: URLSession = .shared
    ) async throws -> ClaudeResponse {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw NSError(domain: "XRepMac", code: 401, userInfo: [NSLocalizedDescriptionKey: "Missing Anthropic API key in Keychain."])
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let body: [String: Any] = [
            "model": model.isEmpty ? "claude-haiku-4-5" : model,
            "max_tokens": maxTokens,
            "system": systemPrompt,
            "messages": [["role": "user", "content": userPrompt]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Anthropic API error"
            throw NSError(domain: "XRepMac", code: 500, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]],
              let text = content.first(where: { ($0["type"] as? String) == "text" })?["text"] as? String else {
            throw NSError(domain: "XRepMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Empty response from Claude."])
        }
        let usage = json["usage"] as? [String: Any]
        let inTok = (usage?["input_tokens"] as? Int) ?? 0
        let outTok = (usage?["output_tokens"] as? Int) ?? 0
        return ClaudeResponse(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            inputTokens: inTok,
            outputTokens: outTok
        )
    }

    public static func generateHooks(
        apiKey: String,
        model: String,
        format: PostFormat,
        context: String,
        session: URLSession = .shared
    ) async throws -> (hooks: [String], inputTokens: Int, outputTokens: Int) {
        let sys = """
        Generate 10 distinct, scroll-stopping opening hooks for X/LinkedIn (\(format.label) format, optimizing for \(format.driver)).
        Each hook should be 1-2 punchy lines, specific, zero hashtags, zero AI clichés.
        Return ONLY a JSON array of 10 strings.
        """
        let res = try await callText(apiKey: apiKey, model: model, systemPrompt: sys, userPrompt: context, maxTokens: 700, session: session)
        let cleaned = res.text
            .replacingOccurrences(of: #"^```(?:json)?\s*|\s*```$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = cleaned.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
           !arr.isEmpty {
            return (Array(arr.prefix(10)), res.inputTokens, res.outputTokens)
        }
        let fallback = cleaned
            .split(separator: "\n")
            .map { $0.replacingOccurrences(of: #"^\d+[.)]\s*"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(10)
            .map { $0 }
        return (fallback, res.inputTokens, res.outputTokens)
    }

    public static func generateAccountPost(
        apiKey: String,
        model: String,
        account: SocialAccountProfile,
        format: PostFormat,
        context: String,
        hook: String? = nil,
        session: URLSession = .shared
    ) async throws -> (title: String, postText: String, inputTokens: Int, outputTokens: Int) {
        let platformGuidance: String
        if account.platform == .x {
            platformGuidance = "Write an X Premium post (\(format.label), optimizing for \(format.driver)), 400-1400 chars, punchy hook, clean line breaks, zero hashtags, zero AI clichés."
        } else if account.kind == .companyPage {
            platformGuidance = "Write a LinkedIn Company Page post for \(account.label): crisp product/engineering update, 3-4 short paragraphs, concrete value, optional 2-3 hashtags at the very end."
        } else {
            platformGuidance = "Write a LinkedIn Personal profile post: 3-5 short readable paragraphs, founder storytelling + engineering takeaway, optional 2-3 hashtags at the very end."
        }

        let sys = """
        Ghostwrite a post strictly for the following isolated social account:
        Account: \(account.label) (\(account.platform.label) · \(account.kind.label))
        Background/Bio: \(account.bio)
        Voice/Persona: \(account.personaPrompt)
        Format rule: \(platformGuidance)
        Never mention unrelated products or accounts outside the provided context.
        Return ONLY valid JSON: {"title":"short 4-7 word angle","postText":"exact post text"}
        """
        let user = [
            hook.map { "Use this opening hook:\n\($0)" },
            "Context:\n\(context)",
        ].compactMap { $0 }.joined(separator: "\n\n")

        let res = try await callText(apiKey: apiKey, model: model, systemPrompt: sys, userPrompt: user, maxTokens: 1000, session: session)
        let cleaned = res.text
            .replacingOccurrences(of: #"^```(?:json)?\s*|\s*```$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = cleaned.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let postText = obj["postText"] as? String {
            let title = (obj["title"] as? String) ?? format.label
            return (title, postText.trimmingCharacters(in: .whitespacesAndNewlines), res.inputTokens, res.outputTokens)
        }
        return (format.label, cleaned, res.inputTokens, res.outputTokens)
    }
}
