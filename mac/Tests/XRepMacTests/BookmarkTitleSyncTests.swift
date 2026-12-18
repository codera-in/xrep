import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Bookmarks: post titles and automatic sync", .serialized)
struct BookmarkTitleSyncTests {
    private func makeStore() -> (AppStateStore, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-bmsync-\(UUID().uuidString)")
        return (AppStateStore(baseDir: tmp, secrets: MemorySecretStore()), tmp)
    }

    @Test("The title is Claude's title, else the post's first sentence cut near 90 characters")
    func titles() {
        var item = BookmarkItem(platform: .linkedin, postId: "1", postUrl: "u", authorName: "Kenny", authorHandle: "",
                                rawText: "Holy Sh*t... this is wild. The team built an MCP server.")
        #expect(item.displayTitle == "Holy Sh*t...")
        item.title = "HexStrike AI: an MCP server with 150+ security tools"
        #expect(item.displayTitle == "HexStrike AI: an MCP server with 150+ security tools")

        let long = String(repeating: "word ", count: 40)
        let t = BookmarkItem.firstSentence(long)
        #expect(t.count <= BookmarkItem.titleMaxChars + 1)
        #expect(t.hasSuffix("…"))
        #expect(BookmarkItem.firstSentence("First line\nsecond line") == "First line")
        #expect(BookmarkItem.firstSentence("  ") == "Untitled post")
    }

    @Test("Enrichment reads Claude's title")
    func enrichTitle() {
        let res = BookmarkEnricher.parseEnrichmentJSON(#"[{"id":"x:1","title":"Mozilla pays founders $125k","summary":"s"}]"#)
        #expect(res.first?.title == "Mozilla pays founders $125k")
        #expect(BookmarkEnricher.model == "haiku")
    }

    @Test("Sync runs every 6 hours per platform while Chrome is connected, never twice at once")
    func autoSync() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.accounts = [
            SocialAccountProfile(platform: .x, kind: .personal, label: "X", targetHandleOrUrl: "me", bio: ""),
            SocialAccountProfile(platform: .linkedin, kind: .personal, label: "LI", targetHandleOrUrl: "me", bio: ""),
        ]
        let t0 = Date()
        store.syncBookmarksIfDue(now: t0)
        #expect(store.jobs.isEmpty)  // Chrome not connected

        store.extensionConnected = true
        store.syncBookmarksIfDue(now: t0)
        #expect(store.jobs.filter { $0.action == .syncBookmarks }.count == 2)
        #expect(store.jobs.first { $0.platform == .x }?.targetUrl == "https://x.com/i/history")

        store.syncBookmarksIfDue(now: t0.addingTimeInterval(60))
        #expect(store.jobs.count == 2)

        for i in store.jobs.indices { store.jobs[i].status = .completed }
        store.syncBookmarksIfDue(now: t0.addingTimeInterval(AppStateStore.bookmarkSyncEvery - 60))
        #expect(store.jobs.count == 2)
        store.syncBookmarksIfDue(now: t0.addingTimeInterval(AppStateStore.bookmarkSyncEvery + 60))
        #expect(store.jobs.count == 4)
    }

    @Test("X times with milliseconds keep their date")
    func xDates() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.ingestBookmarks([BookmarkIngestPayload(platform: .x, postId: "9", postUrl: "u", authorName: "a",
                                                     authorHandle: "@a", rawText: "t", externalLinks: nil,
                                                     savedAt: "2026-12-17T10:00:00.000Z")])
        let day = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: store.bookmarks[0].savedAt).day
        #expect(day == 17)
    }
}
