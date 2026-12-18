import Foundation

/// Topic tags Jev puts on every saved bookmark, so the list can be filtered without Claude.
public enum BookmarkTopic: String, CaseIterable, Sendable {
    case ai = "AI"
    case jobs = "Jobs"
    case devTools = "Dev tools"
    case startups = "Startups"
    case marketing = "Marketing"
    case security = "Security"
    case design = "UI & design"
    case learning = "Learning"

    /// The Jev question key for this topic.
    var key: String {
        switch self {
        case .ai: return "topic_ai"
        case .jobs: return "topic_jobs"
        case .devTools: return "topic_dev_tools"
        case .startups: return "topic_startups"
        case .marketing: return "topic_marketing"
        case .security: return "topic_security"
        case .design: return "topic_design"
        case .learning: return "topic_learning"
        }
    }

    var instructions: String {
        switch self {
        case .ai: return "The post is about AI: models, agents, LLM tools, prompts or AI products."
        case .jobs: return "The post is a job opening, hiring call, job search, or about careers and recruiting."
        case .devTools: return "The post shares or discusses a developer tool, library, open-source project, coding workflow or software engineering."
        case .startups: return "The post is about founding or running a startup: building a product, growth stories, fundraising, founders."
        case .marketing: return "The post is about marketing, distribution, sales, SEO, audience growth or getting users."
        case .security: return "The post is about cybersecurity, hacking, privacy or security tools."
        case .design: return "The post is about UI, UX, product design, visual design or front-end look and feel."
        case .learning: return "The post teaches something: a tutorial, guide, course, lesson or resource list to learn from."
        }
    }
}

public enum BookmarkTagger {
    /// A topic is tagged when Jev's yes-likelihood (noul) is at or above this.
    public static let topicTagAt = 0.6
    /// Bookmarks tagged per run; each is one Jev call.
    public static let tagBatchSize = 20

    public static func requestBody(for item: BookmarkItem) -> [String: Any] {
        var questions: [String: Any] = [:]
        for topic in BookmarkTopic.allCases {
            questions[topic.key] = ["type": "noul", "instructions": topic.instructions]
        }
        let author = [item.authorName, item.authorHandle].filter { !$0.isEmpty }.joined(separator: " · ")
        return [
            "model": "jev-latest",
            "state": "Platform: \(item.platform.label)\nAuthor: \(author)\nSaved post:\n\(item.rawText.prefix(2000))",
            "questions": questions,
        ]
    }

    /// Topics whose noul clears `topicTagAt`, in the fixed topic order. Nil when the reply has no answers.
    public static func parseTopics(_ data: Data) -> [String]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = obj["answers"] as? [String: Any] else { return nil }
        return BookmarkTopic.allCases.compactMap { topic in
            let noul = ((answers[topic.key] as? [String: Any])?["noul"] as? NSNumber)?.doubleValue ?? 0
            return noul >= topicTagAt ? topic.rawValue : nil
        }
    }

    public static func tag(_ item: BookmarkItem, key: String, session: URLSession) async throws -> [String] {
        var req = URLRequest(url: JevService.endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: requestBody(for: item))
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NSError(domain: "Jev", code: code, userInfo: [NSLocalizedDescriptionKey: "Jev returned HTTP \(code)"])
        }
        guard let topics = parseTopics(data) else {
            throw NSError(domain: "Jev", code: code, userInfo: [NSLocalizedDescriptionKey: "Jev reply had no answers"])
        }
        return topics
    }
}

/// LinkedIn's saved-posts page puts the post header into the card text:
/// "Status is offline Connor Hogg • 2nd • 2nd Talent @ Huddel 3d • Fully remote…".
/// This splits it into name, headline and the post itself.
public enum LinkedInHeader {
    private static let pattern = try! NSRegularExpression(
        pattern: #"^(?:Status is \w+\s+)?([^•]{2,80}?)\s*•\s*(?:1st|2nd|3rd\+|Following|Author)?\s*•?\s*(?:(?:1st|2nd|3rd\+)\s+)?(.*?)\s*\b(\d{1,3}(?:mo|yr|m|h|d|w))\s*•\s*(?:Edited\s*•\s*)?(.+)$"#,
        options: [.dotMatchesLineSeparators]
    )

    public static func split(_ raw: String) -> (name: String, headline: String, body: String)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(text.startIndex..., in: text)
        guard let m = pattern.firstMatch(in: text, range: range), m.numberOfRanges == 5 else { return nil }
        func group(_ i: Int) -> String {
            guard let r = Range(m.range(at: i), in: text) else { return "" }
            return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = group(1), body = group(4)
        guard !name.isEmpty, !body.isEmpty else { return nil }
        return (name, group(2), body)
    }
}
