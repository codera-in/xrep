import Foundation

public enum BookmarkIntent: String, Codable, CaseIterable, Sendable {
    case toTry = "To Try"
    case postIdea = "Post Idea"
    case reference = "Reference"
    case toRead = "To Read"
}

public enum BookmarkEnrichmentStatus: String, Codable, Sendable {
    case pending
    case enriched
    case failed
}

public struct BookmarkItem: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let platform: SocialPlatform
    public let postId: String
    public let postUrl: String
    public var authorName: String
    public var authorHandle: String
    public var rawText: String
    public var externalLinks: [String]
    public var linkTitle: String?
    public let savedAt: Date
    public let syncedAt: Date
    public var category: String
    public var intent: BookmarkIntent
    public var tags: [String]
    public var summary: String
    public var takeaway: String
    public var enrichmentStatus: BookmarkEnrichmentStatus
    /// Jev topic tags (`BookmarkTopic` names); nil until Jev has tagged this bookmark.
    public var topics: [String]?
    /// A short title Claude wrote for the post; nil until enriched.
    public var title: String?

    /// The card's title: Claude's title, else the post's first sentence (at most 90 characters).
    public var displayTitle: String {
        if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return Self.firstSentence(rawText)
    }

    public static let titleMaxChars = 90

    /// The first sentence (or line) of a post, cut at a word near `titleMaxChars`.
    public static func firstSentence(_ text: String) -> String {
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var end = flat.endIndex
        if let nl = flat.firstIndex(of: "\n") { end = nl }
        if let r = flat.range(of: #"[.!?](\s|$)"#, options: .regularExpression), r.lowerBound < end {
            end = flat.index(after: r.lowerBound)
        }
        let sentence = String(flat[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard sentence.count > titleMaxChars else { return sentence.isEmpty ? "Untitled post" : sentence }
        let cut = String(sentence.prefix(titleMaxChars))
        let atWord = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
        return atWord.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }

    public init(
        platform: SocialPlatform,
        postId: String,
        postUrl: String,
        authorName: String,
        authorHandle: String,
        rawText: String,
        externalLinks: [String] = [],
        linkTitle: String? = nil,
        savedAt: Date = Date(),
        syncedAt: Date = Date(),
        category: String = "Uncategorized",
        intent: BookmarkIntent = .reference,
        tags: [String] = [],
        summary: String = "",
        takeaway: String = "",
        enrichmentStatus: BookmarkEnrichmentStatus = .pending
    ) {
        self.id = Self.canonicalId(platform: platform, postId: postId)
        self.platform = platform
        self.postId = postId
        self.postUrl = postUrl
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.rawText = rawText
        self.externalLinks = externalLinks
        self.linkTitle = linkTitle
        self.savedAt = savedAt
        self.syncedAt = syncedAt
        self.category = category
        self.intent = intent
        self.tags = tags
        self.summary = summary
        self.takeaway = takeaway
        self.enrichmentStatus = enrichmentStatus
    }

    public static func canonicalId(platform: SocialPlatform, postId: String) -> String {
        "\(platform.rawValue):\(postId.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

public struct BookmarkIngestPayload: Codable, Sendable {
    public let platform: SocialPlatform
    public let postId: String
    public let postUrl: String
    public let authorName: String
    public let authorHandle: String
    public let rawText: String
    public let externalLinks: [String]?
    public let savedAt: String?

    public init(
        platform: SocialPlatform,
        postId: String,
        postUrl: String,
        authorName: String,
        authorHandle: String,
        rawText: String,
        externalLinks: [String]? = nil,
        savedAt: String? = nil
    ) {
        self.platform = platform
        self.postId = postId
        self.postUrl = postUrl
        self.authorName = authorName
        self.authorHandle = authorHandle
        self.rawText = rawText
        self.externalLinks = externalLinks
        self.savedAt = savedAt
    }
}

public struct BookmarkEnrichmentResult: Codable, Sendable, Equatable {
    public let id: String
    public let category: String
    public let intent: BookmarkIntent
    public let tags: [String]
    public let summary: String
    public let takeaway: String
    public var title: String = ""
}

public enum BookmarkEnricher {
    /// Bookmarks are titled and summarized by the cheapest family.
    public static let model = ClaudeFamily.haiku.rawValue

    public static let defaultCategories = [
        "AI & Agents",
        "Engineering",
        "Growth & GTM",
        "Design",
        "Tools",
        "Career",
        "Other",
    ]

    public static func enrichBatch(
        items: [BookmarkItem],
        apiKey: String,
        model: String,
        session: URLSession = .shared
    ) async throws -> (results: [BookmarkEnrichmentResult], inputTokens: Int, outputTokens: Int) {
        guard !items.isEmpty else { return ([], 0, 0) }

        let systemPrompt = """
        Categorize and summarize saved social bookmarks for a software builder.
        Return ONLY a JSON array with one object per bookmark:
        [{"id":"<id>","title":"<what the post is about, at most 12 words>","category":"<one of: AI & Agents, Engineering, Growth & GTM, Design, Tools, Career, Other>","intent":"<one of: To Try, Post Idea, Reference, To Read>","tags":["tag1","tag2"],"summary":"<1 concise sentence>","takeaway":"<1 actionable sentence>"}]
        The title names the post's subject plainly, like a headline: no hype words, no emoji, no author name, no clickbait.
        Keep tags lowercase, 2-4 per item, no # prefix. No markdown fences.
        """

        let payloadLines = items.map { item -> String in
            let links = item.externalLinks.prefix(3).joined(separator: ", ")
            let text = String(item.rawText.prefix(700))
            return """
            - id: \(item.id)
              platform: \(item.platform.label)
              author: \(item.authorName) (\(item.authorHandle))
              links: \(links.isEmpty ? "none" : links)
              text: \(text)
            """
        }.joined(separator: "\n")

        let res = try await ClaudeService.callText(
            apiKey: apiKey,
            model: model,
            systemPrompt: systemPrompt,
            userPrompt: "Bookmarks to categorize:\n\(payloadLines)",
            // About 150 tokens per bookmark with a title; 1,400 cut a batch of 10 short (Dec 18 2026).
            maxTokens: 400 + 250 * items.count,
            session: session
        )

        let parsed = parseEnrichmentJSON(res.text)
        if parsed.isEmpty { throw EnrichError.unreadable(String(res.text.prefix(200))) }
        return (parsed, res.inputTokens, res.outputTokens)
    }

    public enum EnrichError: LocalizedError {
        case unreadable(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let snippet): return "Claude's reply could not be read: \(snippet)"
            }
        }
    }

    public static func parseEnrichmentJSON(_ raw: String) -> [BookmarkEnrichmentResult] {
        let cleaned = raw
            .replacingOccurrences(of: #"^```(?:json)?\s*|\s*```$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let jsonSlice: String
        if let start = cleaned.firstIndex(of: "["), let end = cleaned.lastIndex(of: "]"), start <= end {
            jsonSlice = String(cleaned[start...end])
        } else {
            jsonSlice = cleaned
        }

        guard let data = jsonSlice.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        return arr.compactMap { obj in
            guard let id = obj["id"] as? String, !id.isEmpty else { return nil }
            let category = (obj["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Other"
            let intentRaw = (obj["intent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? BookmarkIntent.reference.rawValue
            let intent = BookmarkIntent(rawValue: intentRaw) ?? .reference
            let tags = ((obj["tags"] as? [String]) ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "#", with: "") }
                .filter { !$0.isEmpty }
                .prefix(4)
                .map { $0 }
            let summary = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let takeaway = (obj["takeaway"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return BookmarkEnrichmentResult(
                id: id,
                category: category.isEmpty ? "Other" : category,
                intent: intent,
                tags: tags,
                summary: summary,
                takeaway: takeaway,
                title: title
            )
        }
    }

    /// Safely fetches the HTML <title> for a public http(s) URL; skips localhost/private IPs.
    public static func fetchLinkTitle(urlString: String, session: URLSession = .shared) async -> String? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              !isPrivateOrLocalHost(host) else {
            return nil
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let html = String(data: data.prefix(65_536), encoding: .utf8) else {
            return nil
        }
        guard let range = html.range(of: #"(?is)<title[^>]*>(.*?)</title>"#, options: .regularExpression) else {
            return nil
        }
        let rawTitle = String(html[range])
            .replacingOccurrences(of: #"(?is)</?title[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return rawTitle.isEmpty ? nil : String(rawTitle.prefix(140))
    }

    private static func isPrivateOrLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }
}
