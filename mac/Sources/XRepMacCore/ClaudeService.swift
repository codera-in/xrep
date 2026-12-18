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
        // Per million tokens. A family name is priced as the current model of that family.
        let old = lower.contains("-4-") || lower.hasSuffix("-4")
        let (inPerM, outPerM): (Double, Double) = lower.contains("sonnet")
            ? (old ? (3.0, 15.0) : (2.0, 10.0))
            : (old ? (1.0, 5.0) : (0.10, 0.50))
        return (Double(inputTokens) / 1_000_000.0) * inPerM + (Double(outputTokens) / 1_000_000.0) * outPerM
    }

    /// Told about every call: (nil, nil) on success, else the HTTP status (nil for a network error)
    /// and the message. XRep Studio uses it to warn about a rejected key or no credit.
    nonisolated(unsafe) public static var observer: (@Sendable (_ status: Int?, _ message: String?) -> Void)?

    public static func callText(
        apiKey: String,
        model: String,
        systemPrompt: String,
        userPrompt: String,
        maxTokens: Int = 900,
        timeout: TimeInterval = 60,
        session: URLSession = .shared
    ) async throws -> ClaudeResponse {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            observer?(401, "Missing Anthropic API key in Keychain.")
            throw NSError(domain: "XRepMac", code: 401, userInfo: [NSLocalizedDescriptionKey: "Missing Anthropic API key in Keychain."])
        }

        // A family name ("haiku"/"sonnet") or any ID becomes the family's newest model.
        let family = model.isEmpty ? ClaudeFamily.haiku.rawValue : model
        var modelId = await ClaudeModels.resolve(family, apiKey: trimmedKey, session: session)
        var thinking = ClaudeModels.thinkingOff(for: modelId)
        var retried = false

        var data = Data()
        var response: URLResponse = URLResponse()
        while true {
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = timeout
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            var body: [String: Any] = [
                "model": modelId,
                "max_tokens": maxTokens,
                "system": systemPrompt,
                "messages": [["role": "user", "content": userPrompt]],
            ]
            if let thinking { body["thinking"] = thinking }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            do {
                (data, response) = try await session.data(for: req)
            } catch {
                observer?(nil, error.localizedDescription)
                throw error
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            guard !retried, !(200..<300).contains(code) else { break }
            let msg = String(decoding: data, as: UTF8.self)
            if code == 404, msg.contains("not_found") {
                // The cached model was retired: look the family up again, once.
                await ClaudeModels.forget(family)
                modelId = await ClaudeModels.resolve(family, apiKey: trimmedKey, session: session)
                thinking = ClaudeModels.thinkingOff(for: modelId)
            } else if code == 400, thinking != nil, msg.contains("thinking") {
                thinking = nil  // a model that refuses this thinking setting runs with its default
            } else {
                break
            }
            retried = true
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "Anthropic API error"
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            observer?(code, msg)
            throw NSError(domain: "XRepMac", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        observer?(nil, nil)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]],
              // Newer models can split the answer over several text blocks.
              case let text = content.filter({ ($0["type"] as? String) == "text" }).compactMap({ $0["text"] as? String }).joined(),
              !text.isEmpty else {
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
        bio: String = "",
        persona: String = "",
        idea: String = "",
        session: URLSession = .shared
    ) async throws -> (hooks: [String], inputTokens: Int, outputTokens: Int) {
        let sys = """
        Write 10 distinct opening hooks for posts by this person (\(format.label) format, optimizing for \(format.driver)).
        Who they are (bio): \(bio.isEmpty ? "(not given)" : bio)
        Their voice: \(persona.isEmpty ? "(not given)" : persona)
        \(topicRule(idea))
        \(truthRule)
        Each hook is 1-2 short lines, zero hashtags, zero AI clichés.
        Return ONLY a JSON array of 10 strings.
        """
        let work = context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Their recent work: (none found). Write hooks as opinions, questions or lessons, with no claims about their results."
            : "Their recent work and notes (the only facts you may use):\n\(context)"
        let user = [topicLine(idea), work].compactMap { $0 }.joined(separator: "\n\n")
        let res = try await callText(apiKey: apiKey, model: model, systemPrompt: sys, userPrompt: user, maxTokens: 700, session: session)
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

    /// `count` post angles on the topic for one account, each with its style (or `fixedStyle` for all).
    public static func generateAngles(
        apiKey: String,
        model: String,
        account: SocialAccountProfile,
        topic: String,
        count: Int,
        briefs: [String],
        fixedStyle: PostFormat?,
        avoid: [String] = [],
        session: URLSession = .shared
    ) async throws -> (angles: [(angle: String, style: PostFormat)], inputTokens: Int, outputTokens: Int) {
        let styles = PostFormat.allCases.map(\.rawValue).joined(separator: ", ")
        let sys = """
        Plan \(count) different posts for this account, one angle each.
        Account: \(account.label) (\(account.platform.label) · \(account.kind.label))
        Bio: \(account.bio.isEmpty ? "(not given)" : account.bio)
        Voice: \(account.personaPrompt.isEmpty ? "(not given)" : account.personaPrompt)
        How to find angles: \(briefs.joined(separator: " / "))
        \(topicRule(topic))
        \(truthRule)
        Each angle is one specific sentence a post can be written from. No two angles may make the same point.
        \(fixedStyle.map { "Every style is \"\($0.rawValue)\"." } ?? "Vary the styles across the plan. Styles: \(styles).")
        Return ONLY a JSON array of \(count) objects: {"angle": "...", "style": "one of: \(styles)"}.
        """
        let user = [topicLine(topic), avoidLine(avoid)].compactMap { $0 }.joined(separator: "\n\n")
        let res = try await callText(apiKey: apiKey, model: model, systemPrompt: sys,
                                     userPrompt: user.isEmpty ? "Plan the posts." : user, maxTokens: 300 + count * 80, session: session)
        return (parseAngles(res.text, fixedStyle: fixedStyle), res.inputTokens, res.outputTokens)
    }

    /// Reads [{"angle","style"}] from Claude's reply; an unknown style falls back to Question.
    static func parseAngles(_ raw: String, fixedStyle: PostFormat?) -> [(angle: String, style: PostFormat)] {
        guard let start = raw.firstIndex(of: "["), let end = raw.lastIndex(of: "]"), start < end,
              let data = String(raw[start...end]).data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let angle = (item["angle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !angle.isEmpty else { return nil }
            let style = fixedStyle ?? (item["style"] as? String).flatMap(PostFormat.init(rawValue:)) ?? .question
            return (angle, style)
        }
    }

    /// What each format looks like on LinkedIn, where posts run longer and threads do not exist.
    /// LinkedIn refuses posts over 3,000 characters; a 3,959-character draft came back Dec 18 2026.
    static let linkedInLength = "Keep the whole post under 2,500 characters (LinkedIn's limit is 3,000)."

    static func linkedInShape(_ format: PostFormat) -> String {
        switch format {
        case .breakdown: return "explain one topic step by step in 4-6 short paragraphs, each making one point."
        case .buildInPublic: return "share what was built or learned, first-hand, in 3-5 short paragraphs with one takeaway."
        case .tutorial: return "a numbered list of 3-7 practical steps or checks, one short line each, with a one-line intro and a one-line close."
        case .hotTake: return "state one clear opinion in the first line, back it with 2-3 short reasons, invite disagreement."
        case .oneLiner: return "one short, quotable line, optionally followed by one sentence of context."
        case .question: return "open with one specific question the reader can answer from their own work, add 2-3 lines of context, end by asking for their answer in the comments."
        }
    }

    /// The typed topic leads. When the work context is empty (topic-only drafting), no repo work is used.
    /// The owner's typed idea is the topic. Without this, the long work context drowns it out.
    static func topicRule(_ idea: String) -> String {
        let topic = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else { return "" }
        return """
        TOPIC (required): everything you write must be about the owner's topic: "\(topic)". \
        Use the work context only where it is relevant to this topic; ignore unrelated projects. \
        The topic itself counts as something you may write about, but still never invent facts or results.
        """
    }

    /// For a plan of many posts on one topic: each post takes a new angle.
    static func avoidLine(_ titles: [String]) -> String? {
        let list = titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !list.isEmpty else { return nil }
        return "Posts already written on this topic (take a clearly different angle, question or example):\n"
            + list.map { "- \($0)" }.joined(separator: "\n")
    }

    static func topicLine(_ idea: String) -> String? {
        let topic = idea.trimmingCharacters(in: .whitespacesAndNewlines)
        return topic.isEmpty ? nil : "Owner's topic (write about this):\n\(topic)"
    }

    /// Shared by the hook and post writers: posts go out under the owner's name, so nothing may be invented.
    static let truthRule = """
    TRUTH RULE (most important): use only facts stated in the bio, the voice notes or the context.
    Never invent numbers (revenue, MRR, users, followers, money spent or earned), employers, \
    funding, accelerators such as YC, failures, launches, quitting a job, locations or life events.
    If the context has no result to report, write an opinion, a question, an observation or a lesson \
    from the work that is described, without claiming outcomes.
    """

    public static func generateAccountPost(
        apiKey: String,
        model: String,
        account: SocialAccountProfile,
        format: PostFormat,
        context: String,
        hook: String? = nil,
        idea: String = "",
        avoid: [String] = [],
        session: URLSession = .shared
    ) async throws -> (title: String, postText: String, inputTokens: Int, outputTokens: Int) {
        let platformGuidance: String
        if account.platform == .x {
            platformGuidance = "Write an X Premium post (\(format.label), optimizing for \(format.driver)), 400-1400 chars, punchy hook, clean line breaks, zero hashtags, zero AI clichés."
        } else if account.kind == .companyPage {
            platformGuidance = "Write a LinkedIn Company Page post for \(account.label) in the \(format.label) format: \(linkedInShape(format)) In the company's voice, concrete value for the reader, optional 2-3 hashtags at the very end. \(linkedInLength)"
        } else {
            platformGuidance = "Write a LinkedIn Personal profile post in the \(format.label) format: \(linkedInShape(format)) First person, plain and readable, optional 2-3 hashtags at the very end. \(linkedInLength)"
        }

        let sys = """
        Ghostwrite a post strictly for the following isolated social account:
        Account: \(account.label) (\(account.platform.label) · \(account.kind.label))
        Background/Bio: \(account.bio)
        Voice/Persona: \(account.personaPrompt)
        Format rule: \(platformGuidance)
        Never mention unrelated products or accounts outside the provided context.
        \(topicRule(idea))
        \(truthRule)
        If the opening hook claims something the context does not support, rewrite the hook so it is true.
        Plain text only: LinkedIn and X show markdown as literal symbols, so never use **bold**, *italics*, # headings or backticks. For a list, start lines with "1." or "→". Emphasis comes from short lines, not symbols.
        Return ONLY valid JSON: {"title":"short 4-7 word angle","postText":"exact post text"}
        """
        let user = [
            topicLine(idea),
            avoidLine(avoid),
            hook.map { "Use this opening hook:\n\($0)" },
            "Context:\n\(context)",
        ].compactMap { $0 }.joined(separator: "\n\n")

        let res = try await callText(apiKey: apiKey, model: model, systemPrompt: sys, userPrompt: user, maxTokens: 2000, session: session)
        let cleaned = res.text
            .replacingOccurrences(of: #"^```(?:json)?\s*|\s*```$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = parsePostJSON(cleaned) {
            return (parsed.title ?? format.label, plainPostText(parsed.postText), res.inputTokens, res.outputTokens)
        }
        return (format.label, plainPostText(cleaned), res.inputTokens, res.outputTokens)
    }

    /// LinkedIn and X show markdown as literal symbols ("**1. How long…**"), which reads as AI text.
    /// Removes **bold**, __bold__, *italic* / _italic_ around words, "# " headings and backticks;
    /// keeps "1." lists, arrows, hashtags, ₹ amounts and asterisks used as plain characters (a lone "*").
    public static func plainPostText(_ text: String) -> String {
        var t = text
        t = t.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        // *word* or *a few words* → the words (not "5 * 3", not a lone "*").
        t = t.replacingOccurrences(of: #"(?<![\w*])\*(?=\S)([^*\n]+?)(?<=\S)\*(?![\w*])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<![\w_])_(?=\S)([^_\n]+?)(?<=\S)_(?![\w_])"#, with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?m)^#{1,6}\s+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "`", with: "")
        return t
    }

    /// Reads {"title": "...", "postText": "..."}. Strict JSON first; when Claude leaves quotes inside
    /// the post unescaped (a quoted question, say), the strict parse fails, so the post is taken from
    /// between `"postText": "` and the last quote before the closing brace. Raw JSON used to be saved
    /// as the post (Dec 17 2026).
    static func parsePostJSON(_ raw: String) -> (title: String?, postText: String)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = text.firstIndex(of: "{"), let e = text.lastIndex(of: "}"), s < e,
           let obj = try? JSONSerialization.jsonObject(with: Data(text[s...e].utf8)) as? [String: Any],
           let post = (obj["postText"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !post.isEmpty {
            return ((obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), post)
        }
        guard let key = text.range(of: #""postText"\s*:\s*""#, options: .regularExpression) else { return nil }
        let post: String
        if let close = text.range(of: #""\s*\}\s*$"#, options: .regularExpression), key.upperBound <= close.lowerBound {
            post = unescapeJSON(String(text[key.upperBound..<close.lowerBound])).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            // Claude hit the token limit mid-post, so the JSON never closes (Dec 18 2026):
            // keep the post up to its last complete sentence.
            post = lastFullSentence(unescapeJSON(String(text[key.upperBound...])))
        }
        guard !post.isEmpty else { return nil }
        var title: String?
        if let t = text.range(of: #""title"\s*:\s*""#, options: .regularExpression),
           let end = text.range(of: #""\s*,\s*"postText""#, options: .regularExpression), t.upperBound <= end.lowerBound {
            title = unescapeJSON(String(text[t.upperBound..<end.lowerBound]))
        }
        return (title, post)
    }

    /// Text up to its last sentence end or line break; the whole text when there is none.
    static func lastFullSentence(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var end: String.Index?
        var i = t.startIndex
        while i < t.endIndex {
            let next = t.index(after: i)
            let c = t[i]
            if c == "\n" || (".!?".contains(c) && next < t.endIndex && t[next].isWhitespace) { end = next }
            i = next
        }
        guard let end else { return t }
        let cut = String(t[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? t : cut
    }

    private static func unescapeJSON(_ s: String) -> String {
        s.replacingOccurrences(of: #"\\"#, with: "\u{0}")
            .replacingOccurrences(of: #"\n"#, with: "\n")
            .replacingOccurrences(of: #"\t"#, with: "\t")
            .replacingOccurrences(of: #"\""#, with: "\"")
            .replacingOccurrences(of: "\u{0}", with: "\\")
    }
}
