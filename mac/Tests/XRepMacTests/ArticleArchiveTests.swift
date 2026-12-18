import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Write: article archive", .serialized)
struct ArticleArchiveTests {
    private func makeStore() -> (AppStateStore, URL, String) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-archive-\(UUID().uuidString)")
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        var page = SocialAccountProfile(platform: .linkedin, kind: .personal, label: "LinkedIn Me", targetHandleOrUrl: "u", bio: "")
        page.postTimes = ["09:30"]
        store.accounts.append(page)
        store.plan.accountIds = [page.id]
        store.plan.topic = "DPDP Act for Small Businesses: One Firm\n1. Intro"
        var c = ArticleCriteria()
        c.words = 800
        store.plan.article = c
        var draft = QueuedPostDraft(accountId: page.id, accountLabel: page.label, platform: .linkedin, format: .breakdown,
                                    title: "Audit", postText: "Teaser", sourceSummary: "Article")
        draft.article = ArticleDraft(title: "Audit in 7 steps", subtitle: "", body: "Body [1].",
                                     references: [ArticleReference(n: 1, title: "Act", url: "https://x", origin: "web search", snippet: "")],
                                     checks: [], unsourced: [])
        store.drafts = [draft]
        return (store, tmp, draft.id)
    }

    @Test("Archive saves a copy under a group, kept in its own file; the draft stays")
    func archive() throws {
        let (store, tmp, draftId) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        #expect(store.suggestedArchiveGroup(topic: store.plan.topic) == "DPDP Act for Small Businesses")
        #expect(store.archiveArticle(draftId: draftId, group: "DPDP for small business"))
        #expect(store.archiveArticle(draftId: draftId, group: "dpdp FOR small business"))  // same group, other capitals
        #expect(store.archiveGroups == ["DPDP for small business"])
        #expect(store.drafts.count == 1)
        #expect(store.suggestedArchiveGroup(topic: "anything") == "DPDP for small business")

        store.clearPlan()
        let reloaded = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        #expect(reloaded.articleArchive.count == 2)
        #expect(reloaded.articleArchive.first?.article.title == "Audit in 7 steps")
        #expect(reloaded.articleArchive.first?.teaser == "Teaser")
    }

    @Test("Restore puts it back in Write as an article card, without Claude")
    func restore() throws {
        let (store, tmp, draftId) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.archiveArticle(draftId: draftId, group: "G")
        store.drafts = []
        store.plan = WritePlan()
        store.articleWriter = { _, _, _, _, _ in Issue.record("Claude must not be called"); throw CancellationError() }
        let id = try #require(store.articleArchive.first?.id)
        store.restoreArchived(id)
        let row = try #require(store.plan.rows.first)
        #expect(row.isArticle == true)
        #expect(store.rowStatus(row) == .draft)
        let draft = try #require(store.drafts.first { $0.id == row.draftId })
        #expect(draft.article?.title == "Audit in 7 steps")
        #expect(draft.postText == "Teaser")
        #expect(draft.scheduledFor != nil)
        #expect(store.plan.article?.words == 800)
    }

    @Test("New article like this fills an empty plan only; search, rename and delete work")
    func reuse() throws {
        let (store, tmp, draftId) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.archiveArticle(draftId: draftId, group: "G")
        let id = try #require(store.articleArchive.first?.id)
        store.plan.rows = [PlanRow(accountId: "x", date: nil, style: .tutorial, angle: "a")]
        #expect(!store.newArticleLike(id))
        store.plan = WritePlan()
        #expect(store.newArticleLike(id))
        #expect(store.plan.topic.hasPrefix("DPDP Act"))
        #expect(store.plan.article?.words == 800)

        #expect(store.archiveByGroup(matching: "audit").first?.items.count == 1)
        #expect(store.archiveByGroup(matching: "nothing here").isEmpty)
        store.renameArchiveGroup("G", to: "DPDP")
        #expect(store.archiveGroups == ["DPDP"])
        store.deleteArchived(id)
        #expect(store.articleArchive.isEmpty)
    }
}
