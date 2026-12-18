import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Write: Article", .serialized)
struct ArticleTests {
    final class Box: @unchecked Sendable {
        var finderCalls = 0
        var fixing: [[String]] = []
        var sourcesSeen: [[ArticleReference]] = []
    }

    static let sources = [
        ArticleReference(n: 1, title: "DPDP Act 2023", url: "https://example.gov/act", origin: "web search", snippet: "All personal data..."),
        ArticleReference(n: 2, title: "Rule 3", url: "https://example.gov/rule3", origin: "link you pasted", snippet: ""),
    ]

    private func makeStore() -> (AppStateStore, URL, Box) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-article-\(UUID().uuidString)")
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        var page = SocialAccountProfile(platform: .linkedin, kind: .personal, label: "LinkedIn Me", targetHandleOrUrl: "u", bio: "")
        page.postTimes = ["09:30"]
        store.accounts.append(page)
        store.plan.accountIds = [page.id]
        store.plan.topic = "DPDP audit for clinics"
        var criteria = ArticleCriteria()
        criteria.words = 800
        criteria.mustCover = "Consent\n- Checklist"
        store.plan.article = criteria
        let box = Box()
        store.articleSourceFinder = { _, _ in box.finderCalls += 1; return Self.sources }
        store.articleWriter = { _, plan, sources, fixing, _ in
            box.fixing.append(fixing)
            box.sourcesSeen.append(sources)
            let article = ArticleDraft(
                title: "Audit in 7 steps", subtitle: "For clinic owners",
                body: "## Start\n\nAll patient data counts [1]. Most clinics keep CCTV for 90 days.",
                references: sources,
                checks: [ArticleCheck(criterion: "About 800 words", met: false, note: "13 words"), ArticleCheck(criterion: "Consent", met: true)],
                unsourced: ["Most clinics keep CCTV for 90 days."])
            return (article, "Teaser for \(plan.topic)")
        }
        return (store, tmp, box)
    }

    @Test("Draft article makes one article row per account, with the teaser as the post")
    func drafts() async throws {
        let (store, tmp, box) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.draftArticle()
        #expect(box.finderCalls == 1)
        #expect(store.plan.rows.count == 1)
        let row = try #require(store.plan.rows.first)
        #expect(row.isArticle == true)
        #expect(row.angle == "Article: Audit in 7 steps")
        let draft = try #require(store.drafts.first { $0.id == row.draftId })
        #expect(draft.postText == "Teaser for DPDP audit for clinics")
        #expect(draft.article?.title == "Audit in 7 steps")
        #expect(draft.scheduledFor != nil)
        #expect(store.rowStatus(row) == .draft)
    }

    @Test("Rewrite to fix reuses the sources and sends the flagged problems")
    func rewriteFix() async throws {
        let (store, tmp, box) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.draftArticle()
        let row = try #require(store.plan.rows.first)
        let oldDraft = try #require(row.draftId)
        await store.rewriteArticle(row.id, fix: true)
        #expect(box.finderCalls == 1)  // no second web search
        #expect(box.sourcesSeen.last == Self.sources)
        let fixing = try #require(box.fixing.last)
        #expect(fixing.contains { $0.contains("About 800 words") })
        #expect(fixing.contains { $0.contains("CCTV for 90 days") })
        #expect(!fixing.contains { $0.contains("Consent") })
        #expect(store.drafts.count == 1)
        #expect(store.drafts.first?.id != oldDraft)
        #expect(store.plan.rows.first?.draftId == store.drafts.first?.id)
    }

    @Test("Removing an unsourced sentence takes it out of the body; Keep only clears the flag")
    func unsourced() async throws {
        let (store, tmp, _) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.draftArticle()
        let id = try #require(store.drafts.first?.id)
        store.resolveUnsourced(draftId: id, sentence: "Most clinics keep CCTV for 90 days.", remove: true)
        let a = try #require(store.drafts.first?.article)
        #expect(!a.body.contains("CCTV"))
        #expect(a.unsourced.isEmpty)
        #expect(a.checks.first?.note == "\(a.wordCount) words")
    }

    @Test("The sectioned reply is read: title, body without its own title or reference list, checks, unsourced, length")
    func parse() throws {
        let raw = """
        ===TITLE===
        # Your clinic is a data business
        ===SUBTITLE===
        For clinic owners
        ===ARTICLE===
        # Your clinic is a data business

        ## What you hold
        Patient data is personal data [1]. Clinics store too much.

        ## References
        [1] Act — https://x
        ===TEASER===
        **Your clinic** holds more data than you think.
        ===CHECKS===
        yes :: Consent :: section 2
        no :: Checklist :: missing
        ===UNSOURCED===
        Clinics store too much.
        A sentence that is not in the body.
        """
        var criteria = ArticleCriteria()
        criteria.words = 800
        let res = try #require(ArticleService.parse(raw, criteria: criteria, sources: Self.sources))
        #expect(res.article.title == "Your clinic is a data business")
        #expect(res.article.subtitle == "For clinic owners")
        #expect(res.article.body.hasPrefix("## What you hold"))
        #expect(!res.article.body.contains("References"))
        #expect(res.teaser == "Your clinic holds more data than you think.")
        #expect(res.article.checks.map(\.criterion) == ["About 800 words", "Consent", "Checklist"])
        #expect(res.article.checks.map(\.met) == [false, true, false])
        #expect(res.article.unsourced == ["Clinics store too much."])
        #expect(res.article.citedReferences.map(\.n) == [1])
        #expect(res.article.fullMarkdown.contains("## References\n\n1. [DPDP Act 2023](https://example.gov/act)"))
        #expect(res.article.fullMarkdown.contains("Patient data is personal data [[1]](https://example.gov/act)."))
        #expect(ArticleHTML.html(res.article.fullMarkdown).contains("<a href=\"https://example.gov/act\">[1]</a>"))
        #expect(!res.article.fullMarkdown.contains("Rule 3"))
        #expect(ArticleService.parse("no sections", criteria: criteria, sources: []) == nil)
        let loose = "**=== Title ===**\nT\n## === ARTICLE ===\nBody text [1].\n=== Teaser ===\nShort."
        let l = try #require(ArticleService.parse(loose, criteria: criteria, sources: Self.sources))
        #expect(l.article.title == "T")
        #expect(l.article.body == "Body text [1].")
        #expect(l.teaser == "Short.")
    }

    @Test("The prompt asks for simple words, cited facts and the must-cover points")
    func prompt() {
        let acc = SocialAccountProfile(platform: .linkedin, kind: .personal, label: "Me", targetHandleOrUrl: "u", bio: "")
        var c = ArticleCriteria()
        c.mustCover = "Consent"
        let sys = ArticleService.systemPrompt(account: acc, criteria: c)
        #expect(sys.contains("simple, everyday English"))
        #expect(sys.contains("Never invent a source"))
        #expect(sys.contains("If the topic is an outline, follow its sections"))
        #expect(ArticleService.searchQuery("DPDP Act for Small Businesses\n\n1. Introduction (250 words)") == "DPDP Act for Small Businesses")
        #expect(ArticleService.searchQuery("Good pick. Here's an outline built around one made-up firm.\n\nDPDP Act for Small Businesses: One Firm, Start to Finish\n1. Intro") == "DPDP Act for Small Businesses: One Firm, Start to Finish")
        let user = ArticleService.userPrompt(topic: "T", criteria: c, sources: Self.sources, fixing: [])
        #expect(user.contains("- Consent"))
        #expect(user.contains("[2] Rule 3 — https://example.gov/rule3\n(title only"))
    }

    @Test("Bookmarks that share topic words are matched, best first")
    func bookmarks() {
        let a = BookmarkItem(platform: .linkedin, postId: "1", postUrl: "u1", authorName: "A", authorHandle: "", rawText: "DPDP rules for clinics and consent")
        let b = BookmarkItem(platform: .linkedin, postId: "2", postUrl: "u2", authorName: "B", authorHandle: "", rawText: "Clinics growth tips")
        let c = BookmarkItem(platform: .x, postId: "3", postUrl: "u3", authorName: "C", authorHandle: "", rawText: "Nothing related")
        // Three topic words, so a bookmark needs two of them: "2" has only "clinics".
        let found = ArticleService.matchingBookmarks([b, c, a], topic: "DPDP consent for clinics", limit: 4)
        #expect(found.map(\.postId) == ["1"])
        #expect(ArticleService.matchingBookmarks([b, c, a], topic: "clinics", limit: 4).map(\.postId) == ["2", "1"])
    }

    @Test("Markdown becomes HTML with headings, lists, bold and links")
    func html() {
        let html = ArticleHTML.html("# T\n\n## Steps\n1. One **bold**\n2. Two\n\n- a <b>\n\nSee https://example.com now.")
        #expect(html.contains("<h1>T</h1>"))
        #expect(html.contains("<h2>Steps</h2>"))
        #expect(html.contains("<ol>\n<li>One <b>bold</b></li>\n<li>Two</li>\n</ol>"))
        #expect(html.contains("<ul>\n<li>a &lt;b&gt;</li>\n</ul>"))
        #expect(html.contains("<a href=\"https://example.com\">https://example.com</a>"))
    }

    @Test("Plans saved before articles still load")
    func oldPlan() throws {
        let data = Data(#"{"topic":"t","accountIds":[],"days":7,"times":[],"source":"hook_lab","rows":[]}"#.utf8)
        let plan = try JSONDecoder().decode(WritePlan.self, from: data)
        #expect(plan.article == nil)
    }
}
