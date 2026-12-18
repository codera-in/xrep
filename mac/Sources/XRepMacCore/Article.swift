import Foundation

/// What the owner asks of an article (Write → Style: Article).
public struct ArticleCriteria: Codable, Sendable, Equatable {
    /// Target length in words: 800, 1,500 or 2,500.
    public var words: Int = 1500
    /// Who reads it, e.g. "Clinic owners, non-technical".
    public var reader: String = ""
    /// Points the article must cover, one per line.
    public var mustCover: String = ""
    /// Search the web (Exa) for references.
    public var useWeb: Bool = true
    /// Use the owner's saved bookmarks that match the topic.
    public var useBookmarks: Bool = true
    /// Links to cite, one per line. Always used.
    public var links: String = ""

    public init() {}

    public static let lengths = [800, 1500, 2500]

    public var mustCoverList: [String] { Self.lines(mustCover) }
    public var linkList: [String] { Self.lines(links).filter { $0.lowercased().hasPrefix("http") } }

    static func lines(_ s: String) -> [String] {
        s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^[-•*]\s*"#, with: "", options: .regularExpression) }
            .filter { !$0.isEmpty }
    }
}

/// One source the article may cite, by its number.
public struct ArticleReference: Codable, Sendable, Equatable, Identifiable {
    public var n: Int
    public var title: String
    public var url: String
    /// "web search", "your bookmarks" or "link you pasted".
    public var origin: String
    /// What Claude may draw facts from. Empty when only the title is known.
    public var snippet: String

    public var id: Int { n }

    public init(n: Int, title: String, url: String, origin: String, snippet: String) {
        self.n = n
        self.title = title
        self.url = url
        self.origin = origin
        self.snippet = snippet
    }
}

/// One criteria line, ticked or flagged after drafting.
public struct ArticleCheck: Codable, Sendable, Equatable {
    public var criterion: String
    public var met: Bool
    public var note: String

    public init(criterion: String, met: Bool, note: String = "") {
        self.criterion = criterion
        self.met = met
        self.note = note
    }
}

/// The article drafted with a post. Its body is Markdown that cites references as [n].
public struct ArticleDraft: Codable, Sendable, Equatable {
    public var title: String
    public var subtitle: String
    public var body: String
    public var references: [ArticleReference]
    public var checks: [ArticleCheck]
    /// Sentences that state a fact without a reference; the owner removes or keeps each.
    public var unsourced: [String]

    public init(title: String, subtitle: String, body: String, references: [ArticleReference], checks: [ArticleCheck], unsourced: [String]) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.references = references
        self.checks = checks
        self.unsourced = unsourced
    }

    public var wordCount: Int { Self.words(in: body) }

    /// Reading time at 220 words a minute.
    public var minutes: Int { max(1, Int((Double(wordCount) / 220).rounded())) }

    /// Only the references the body cites, in number order.
    public var citedReferences: [ArticleReference] {
        references.filter { body.contains("[\($0.n)]") }
    }

    /// Title, subtitle, body and the reference list, as one Markdown document.
    public var fullMarkdown: String {
        var parts = ["# \(title)"]
        if !subtitle.isEmpty { parts.append("_\(subtitle)_") }
        parts.append(linkedBody)
        let refs = citedReferences
        if !refs.isEmpty {
            parts.append("## References\n\n" + refs.map { "\($0.n). [\($0.title)](\($0.url))" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    /// The body with each [n] made a link to its source, so citations stay clickable when pasted.
    public var linkedBody: String {
        var out = body
        for r in citedReferences where r.url.lowercased().hasPrefix("http") {
            out = out.replacingOccurrences(of: "[\(r.n)]", with: "[[\(r.n)]](\(r.url))")
        }
        return out
    }

    static func words(in s: String) -> Int {
        s.split { $0.isWhitespace }.filter { $0.contains(where: \.isLetter) || $0.contains(where: \.isNumber) }.count
    }
}

/// Gathers the sources an article may cite. Tests put a fake here.
public typealias ArticleSourceFinder = @MainActor (_ plan: WritePlan, _ store: AppStateStore) async -> [ArticleReference]

/// Writes the article and its teaser post from the plan and the sources. `fixing` lists what the
/// last draft missed. Tests put a fake here.
public typealias ArticleWriter = @MainActor (_ account: SocialAccountProfile, _ plan: WritePlan, _ sources: [ArticleReference], _ fixing: [String], _ store: AppStateStore) async throws -> (article: ArticleDraft, teaser: String)

public enum ArticleService {
    /// Long, cited writing needs a stronger model than the posts' Haiku (approved Dec 18 2026).
    public static let model = ClaudeFamily.sonnet.rawValue
    /// A length is met within this share of the target.
    public static let lengthSlack = 0.25
    public static let webResults = 5
    public static let bookmarkResults = 4
    public static let snippetChars = 1200

    /// The topic box may hold a whole pasted outline; the web search uses only its first line.
    /// Prefers the first title-like line (short, not a sentence), so a pasted chat line such as
    /// "Good pick. Here's an outline…" above the title is skipped.
    public static func searchQuery(_ topic: String) -> String {
        let lines = topic.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let titleLike = lines.first { $0.count <= 110 && !$0.hasSuffix(".") && !$0.hasSuffix(":") && $0.first?.isNumber != true }
        return String((titleLike ?? lines.first ?? topic).prefix(200))
    }

    // MARK: prompt

    /// Owner's ask (Dec 18 2026): simple vocabulary.
    static let plainWordsRule = """
    Words: simple, everyday English a 12-year-old or a non-native reader follows. Short sentences \
    (under 20 words). Use common words ("use", not "leverage"; "help", not "facilitate"; "start", not \
    "commence"). Explain any legal or technical term in plain words the first time it appears. \
    No jargon, no buzzwords, no filler such as "in today's fast-paced world" or "delve".
    """

    static func systemPrompt(account: SocialAccountProfile, criteria: ArticleCriteria) -> String {
        let where_ = account.platform == .x ? "an X Article (X Premium long-form)" : "a LinkedIn article"
        let teaser = account.platform == .x
            ? "an X post of 400-1,200 characters"
            : "a LinkedIn post under 1,500 characters"
        return """
        You write \(where_) for this account:
        Account: \(account.label) (\(account.platform.label) · \(account.kind.label))
        Background/Bio: \(account.bio)
        Voice/Persona: \(account.personaPrompt)

        Length: about \(criteria.words) words in the body.
        Reader: \(criteria.reader.isEmpty ? "the account's usual audience" : criteria.reader)

        REFERENCES RULE (most important): the user message lists numbered sources. Every fact, number, \
        date, law, rule or quote must come from one of them and carry its number right after it, like [2]. \
        Never invent a source, a URL, a statistic, a client, a result or a quote. If the sources do not \
        support a point, say it as the author's opinion or advice, without a number.
        \(ClaudeService.truthRule)
        If the topic is an outline, follow its sections and order. If it asks for a made-up example \
        (a sample firm), say plainly that it is an example ("Take a 25-person dental clinic as an \
        example"), never present it as a real client, and give it no invented results.

        \(plainWordsRule)

        Formatting: Markdown. Use "## " for section headings (4-7 sections), "- " for bullet lists and \
        "1. " for steps, **bold** sparingly, short paragraphs of 1-3 sentences. No "# " title in the body, \
        no reference list (the app adds it), no tables, no emoji.
        The teaser is \(teaser) in plain text (no Markdown symbols) that makes the article's main point \
        and stands on its own. No link and no placeholder for one.

        Reply in exactly these sections, each marker on its own line:
        ===TITLE===
        the article title, under 90 characters
        ===SUBTITLE===
        one line saying who it is for
        ===ARTICLE===
        the body in Markdown
        ===TEASER===
        the teaser post
        ===CHECKS===
        one line per "must cover" point: yes :: <the point> :: <where it is covered, or why not>
        ===UNSOURCED===
        each sentence of the body that states a fact without a [n] reference, one per line, or "none"
        """
    }

    static func userPrompt(topic: String, criteria: ArticleCriteria, sources: [ArticleReference], fixing: [String]) -> String {
        var parts = ["Topic: \(topic)"]
        let must = criteria.mustCoverList
        if !must.isEmpty { parts.append("Must cover:\n" + must.map { "- \($0)" }.joined(separator: "\n")) }
        if sources.isEmpty {
            parts.append("Sources: none. Write from the topic as opinion and advice, with no facts that need a source.")
        } else {
            parts.append("Sources:\n" + sources.map { s in
                "[\(s.n)] \(s.title) — \(s.url)\n" + (s.snippet.isEmpty ? "(title only: cite it only for what the title says)" : s.snippet)
            }.joined(separator: "\n\n"))
        }
        if !fixing.isEmpty {
            parts.append("The last draft had these problems; fix them in this one:\n" + fixing.map { "- \($0)" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: reply

    /// Reads the sectioned reply. Nil when the article body is missing.
    public static func parse(_ raw: String, criteria: ArticleCriteria, sources: [ArticleReference]) -> (article: ArticleDraft, teaser: String)? {
        var sections: [String: [String]] = [:]
        var current: String?
        for line in raw.components(separatedBy: "\n") {
            if let name = sectionMarker(line) {
                current = name
                sections[name] = []
            } else if let c = current {
                sections[c, default: []].append(line)
            }
        }
        func text(_ key: String) -> String {
            (sections[key] ?? []).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var body = text("ARTICLE")
        guard !body.isEmpty else { return nil }
        // The app adds the title and the reference list itself.
        body = body.replacingOccurrences(of: #"(?m)^# [^\n]*\n+"#, with: "", options: .regularExpression)
        if let refs = body.range(of: #"(?m)^#{1,3}\s*(References|Sources)\s*$"#, options: .regularExpression) {
            body = String(body[..<refs.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let title = text("TITLE").replacingOccurrences(of: #"^#\s*"#, with: "", options: .regularExpression)
        let checks: [ArticleCheck] = text("CHECKS").split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.components(separatedBy: "::").map { $0.trimmingCharacters(in: .whitespaces) }
            guard p.count >= 2, !p[1].isEmpty else { return nil }
            return ArticleCheck(criterion: p[1], met: p[0].lowercased().hasPrefix("y"), note: p.count > 2 ? p[2] : "")
        }
        let unsourced = text("UNSOURCED").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^[-•*]\s*"#, with: "", options: .regularExpression) }
            .filter { !$0.isEmpty && $0.lowercased() != "none" && body.contains($0) }
        var article = ArticleDraft(title: title.isEmpty ? "Untitled article" : title, subtitle: text("SUBTITLE"),
                                   body: body, references: sources, checks: checks, unsourced: unsourced)
        article.checks.insert(lengthCheck(article, target: criteria.words), at: 0)
        return (article, ClaudeService.plainPostText(text("TEASER")))
    }

    static let sectionNames: Set<String> = ["TITLE", "SUBTITLE", "ARTICLE", "TEASER", "CHECKS", "UNSOURCED"]

    /// "===ARTICLE===", "=== Article ===", "**===ARTICLE===**", "## ===ARTICLE===" → "ARTICLE".
    static func sectionMarker(_ line: String) -> String? {
        let t = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*#`_")))
        guard t.hasPrefix("==="), t.hasSuffix("==="), t.count > 6 else { return nil }
        let name = t.trimmingCharacters(in: CharacterSet(charactersIn: "= ")).uppercased()
        return sectionNames.contains(name) ? name : nil
    }

    static func lengthCheck(_ a: ArticleDraft, target: Int) -> ArticleCheck {
        let wc = a.wordCount
        let met = abs(Double(wc - target)) <= Double(target) * lengthSlack
        return ArticleCheck(criterion: "About \(target.formatted()) words", met: met, note: "\(wc.formatted()) words")
    }

    /// What a rewrite should fix: unmet checks and unsourced sentences.
    public static func problems(_ a: ArticleDraft) -> [String] {
        a.checks.filter { !$0.met }.map { "Not met: \($0.criterion) (\($0.note))" }
            + a.unsourced.map { "Fact without a reference; cite a source or say it as opinion: \"\($0)\"" }
    }

    // MARK: sources

    /// Bookmarks that share the most topic words, best first.
    public static func matchingBookmarks(_ items: [BookmarkItem], topic: String, limit: Int) -> [BookmarkItem] {
        let stop: Set<String> = ["about", "with", "that", "this", "from", "your", "their", "what", "will", "have", "into", "they", "them", "more", "than", "when", "how", "why"]
        let words = Set(topic.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 && !stop.contains($0) })
        guard !words.isEmpty else { return [] }
        let need = words.count <= 2 ? 1 : 2
        let scored = items.map { item -> (BookmarkItem, Int) in
            let hay = ([item.rawText, item.summary, item.linkTitle ?? ""] + (item.topics ?? [])).joined(separator: " ").lowercased()
            return (item, words.filter { hay.contains($0) }.count)
        }
        return scored.filter { $0.1 >= need }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// One Exa search with page text. Returns (title, url, text) and the cost Exa reports.
    public static func exaSearch(query: String, key: String, count: Int, session: URLSession = .shared) async throws -> (results: [(title: String, url: String, text: String)], usd: Double) {
        var req = URLRequest(url: KeyChecks.exaBase.appendingPathComponent("search"))
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "query": query, "type": "auto", "numResults": count,
            "contents": ["text": ["maxCharacters": snippetChars]],
        ])
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw NSError(domain: "Exa", code: code, userInfo: [NSLocalizedDescriptionKey: "Exa search returned HTTP \(code)"])
        }
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let results = (obj["results"] as? [[String: Any]] ?? []).compactMap { r -> (String, String, String)? in
            guard let url = r["url"] as? String, !url.isEmpty else { return nil }
            let title = (r["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
            return (title, url, (r["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let usd = ((obj["costDollars"] as? [String: Any])?["total"] as? NSNumber)?.doubleValue ?? 0
        return (results.map { (title: $0.0, url: $0.1, text: $0.2) }, usd)
    }
}

extension AppStateStore {
    /// Pasted links, then a web search, then matching bookmarks, numbered from 1.
    public static let defaultArticleSourceFinder: ArticleSourceFinder = { plan, store in
        guard let criteria = plan.article else { return [] }
        var found: [(title: String, url: String, origin: String, snippet: String)] = []
        for link in criteria.linkList.prefix(6) {
            let title = await BookmarkEnricher.fetchLinkTitle(urlString: link) ?? link
            found.append((title, link, "link you pasted", ""))
        }
        let key = store.secrets.value(KeyChecks.exaKeyName).trimmingCharacters(in: .whitespacesAndNewlines)
        if criteria.useWeb, !key.isEmpty {
            do {
                let res = try await ArticleService.exaSearch(query: ArticleService.searchQuery(plan.topic), key: key, count: ArticleService.webResults)
                found += res.results.map { ($0.title, $0.url, "web search", $0.text) }
                store.log(level: .info, source: "article", message: "Exa found \(res.results.count) source(s)" + (res.usd > 0 ? String(format: " · $%.4f", res.usd) : ""))
            } catch {
                store.log(level: .error, source: "article", message: "Exa search failed: \(error.localizedDescription)")
            }
        }
        if criteria.useBookmarks {
            for b in ArticleService.matchingBookmarks(store.bookmarks, topic: plan.topic, limit: ArticleService.bookmarkResults) {
                let title = b.summary.isEmpty ? "\(b.authorName) on \(b.platform.label)" : b.summary
                found.append((title, b.postUrl, "your bookmarks", String(b.rawText.prefix(ArticleService.snippetChars))))
            }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.url).inserted }.enumerated().map { i, s in
            ArticleReference(n: i + 1, title: s.title, url: s.url, origin: s.origin, snippet: s.snippet)
        }
    }

    public static let claudeArticleWriter: ArticleWriter = { account, plan, sources, fixing, store in
        let criteria = plan.article ?? ArticleCriteria()
        let res = try await ClaudeService.callText(
            apiKey: store.secrets.value("anthropicApiKey"),
            model: ArticleService.model,
            systemPrompt: ArticleService.systemPrompt(account: account, criteria: criteria),
            userPrompt: ArticleService.userPrompt(topic: plan.topic, criteria: criteria, sources: sources, fixing: fixing),
            maxTokens: min(8000, criteria.words * 2 + 1500),
            timeout: 240
        )
        store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens, model: ArticleService.model)
        guard let parsed = ArticleService.parse(res.text, criteria: criteria, sources: sources) else {
            store.log(level: .warn, source: "article", message: "Unreadable article reply (\(res.outputTokens) tokens out), starts: \(res.text.prefix(300))")
            throw NSError(domain: "XRepMac", code: 0, userInfo: [NSLocalizedDescriptionKey: "Claude's article came back without a body. Try again."])
        }
        return parsed
    }

    /// Style: Article → one article (with its teaser post) per ticked account, at its next free slot.
    public func draftArticle() async {
        guard plan.article != nil else { return }
        let targets = accounts.filter { plan.accountIds.contains($0.id) }
        guard !targets.isEmpty else { statusMessage = "Tick at least one account."; return }
        guard !plan.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { statusMessage = "Write the topic first."; return }
        plan.justScheduled = nil
        statusMessage = "Finding sources..."
        let sources = await articleSourceFinder(plan, self)
        plan.rows = targets.map { acc in
            var row = PlanRow(accountId: acc.id, date: nextFreeSlot(accountId: acc.id, times: plan.times.isEmpty ? nil : plan.times),
                              style: .breakdown, angle: "Article: \(plan.topic.trimmingCharacters(in: .whitespacesAndNewlines))")
            row.isArticle = true
            return row
        }
        savePlan()
        var written = 0
        for row in plan.rows where await writeArticleRow(row.id, sources: sources, fixing: []) { written += 1 }
        if written > 0 { statusMessage = "\(written) article\(written == 1 ? "" : "s") drafted from \(sources.count) source\(sources.count == 1 ? "" : "s"). Read, then schedule the teaser." }
    }

    /// Writes (or rewrites) one article row. `sources` nil = reuse the old draft's, else search again.
    @discardableResult
    func writeArticleRow(_ rowId: String, sources: [ArticleReference]?, fixing: [String]) async -> Bool {
        guard let i = plan.rows.firstIndex(where: { $0.id == rowId }),
              let acc = accounts.first(where: { $0.id == plan.rows[i].accountId }) else { return false }
        let old = plan.rows[i].draftId.flatMap { id in drafts.first { $0.id == id } }
        let refs: [ArticleReference]
        if let sources { refs = sources } else if let kept = old?.article?.references { refs = kept } else { refs = await articleSourceFinder(plan, self) }
        statusMessage = "Writing the article for \(acc.label) (Sonnet, about a minute)..."
        do {
            let res = try await articleWriter(acc, plan, refs, fixing, self)
            var draft = QueuedPostDraft(
                accountId: acc.id, accountLabel: acc.label, platform: acc.platform,
                targetUrl: (acc.platform == .linkedin && acc.kind == .companyPage) ? acc.targetHandleOrUrl : nil,
                format: .breakdown, title: res.article.title, postText: res.teaser, sourceSummary: "Article",
                scheduledFor: rowDate(plan.rows[i])
            )
            draft.article = res.article
            if let old { drafts.removeAll { $0.id == old.id } }
            drafts.append(draft)
            saveDrafts()
            if let j = plan.rows.firstIndex(where: { $0.id == rowId }) {
                plan.rows[j].draftId = draft.id
                plan.rows[j].date = draft.scheduledFor
                plan.rows[j].angle = "Article: \(res.article.title)"
            }
            savePlan()
            return true
        } catch {
            log(level: .error, source: acc.label, message: "Article failed: \(error.localizedDescription)")
            statusMessage = error.localizedDescription
            return false
        }
    }

    /// ↻ Rewrite on an article card. `fix` = aim the rewrite at the flagged checks and sentences.
    public func rewriteArticle(_ rowId: String, fix: Bool) async {
        guard let row = plan.rows.first(where: { $0.id == rowId }), rowStatus(row) == .draft,
              let article = row.draftId.flatMap({ id in drafts.first { $0.id == id }?.article }) else { return }
        await writeArticleRow(rowId, sources: nil, fixing: fix ? ArticleService.problems(article) : [])
    }

    /// Unsourced sentence: Remove takes it out of the body; Keep only clears the flag.
    public func resolveUnsourced(draftId: String, sentence: String, remove: Bool) {
        guard let i = drafts.firstIndex(where: { $0.id == draftId }), var a = drafts[i].article else { return }
        if remove {
            a.body = a.body.replacingOccurrences(of: sentence, with: "")
                .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            if let k = a.checks.firstIndex(where: { $0.criterion.hasPrefix("About ") && $0.criterion.hasSuffix(" words") }) {
                let target = Int(a.checks[k].criterion.filter(\.isNumber)) ?? a.wordCount
                a.checks[k] = ArticleService.lengthCheck(a, target: target)
            }
        }
        a.unsourced.removeAll { $0 == sentence }
        drafts[i].article = a
        saveDrafts()
    }
}

/// Markdown → simple HTML for the clipboard, so LinkedIn's article editor keeps headings and lists.
public enum ArticleHTML {
    public static func html(_ markdown: String) -> String {
        var out: [String] = []
        var list: String?
        var para: [String] = []
        func flushPara() { if !para.isEmpty { out.append("<p>\(inline(para.joined(separator: " ")))</p>"); para = [] } }
        func closeList() { if let l = list { out.append("</\(l)>"); list = nil } }
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flushPara(); closeList(); continue }
            if let m = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flushPara(); closeList()
                let level = min(3, max(1, line[m].filter { $0 == "#" }.count))
                out.append("<h\(level)>\(inline(String(line[m.upperBound...])))</h\(level)>")
            } else if let m = line.range(of: #"^[-*•]\s+"#, options: .regularExpression) {
                flushPara()
                if list != "ul" { closeList(); out.append("<ul>"); list = "ul" }
                out.append("<li>\(inline(String(line[m.upperBound...])))</li>")
            } else if let m = line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                flushPara()
                if list != "ol" { closeList(); out.append("<ol>"); list = "ol" }
                out.append("<li>\(inline(String(line[m.upperBound...])))</li>")
            } else {
                closeList()
                para.append(line)
            }
        }
        flushPara(); closeList()
        return out.joined(separator: "\n")
    }

    static func inline(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        t = t.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<b>$1</b>", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<![\w*])[*_](?=\S)(.+?)(?<=\S)[*_](?![\w*])"#, with: "<i>$1</i>", options: .regularExpression)
        // Link text may hold one level of brackets: a citation "[[1]](url)" shows as "[1]".
        t = t.replacingOccurrences(of: #"\[((?:[^\[\]]|\[[^\]]*\])+)\]\((https?://[^)\s]+)\)"#, with: "<a href=\"$2\">$1</a>", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?<![">])(https?://[^\s<]+)"#, with: "<a href=\"$1\">$1</a>", options: .regularExpression)
        return t
    }
}
