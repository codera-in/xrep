import Foundation
import Testing
@testable import XRepMacCore

/// Stands in for api.typesafe.ai in the tagging tests.
private final class FakeJev: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var calls = 0
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = ""

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        FakeJev.calls += 1
        let response = HTTPURLResponse(url: request.url!, statusCode: FakeJev.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(FakeJev.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
@Suite("Bookmark Jev tags and LinkedIn header cleanup", .serialized)
struct BookmarkTopicsTests {
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeJev.self]
        return URLSession(configuration: config)
    }

    private func makeStore(jevKey: Bool) -> (AppStateStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-topics-\(UUID().uuidString)")
        let secrets = MemorySecretStore()
        if jevKey { secrets.set("typesafeApiKey", "jev-test") }
        return (AppStateStore(baseDir: dir, secrets: secrets), dir)
    }

    private func payload(_ id: String, _ text: String, platform: SocialPlatform = .linkedin) -> BookmarkIngestPayload {
        BookmarkIngestPayload(platform: platform, postId: id, postUrl: "https://example.com/\(id)",
                              authorName: "LinkedIn Member", authorHandle: "", rawText: text)
    }

    @Test("LinkedIn saved-post headers split into name, headline and the post")
    func splitsHeader() throws {
        let a = try #require(LinkedInHeader.split("Status is offline Connor Hogg • 2nd • 2nd Talent @ Huddel 3d • Fully remote. Founding-level ownership."))
        #expect(a.name == "Connor Hogg")
        #expect(a.headline == "Talent @ Huddel")
        #expect(a.body == "Fully remote. Founding-level ownership.")

        let b = try #require(LinkedInHeader.split("Status is offline Kenny Felix • 3rd+ • 3rd+ Cyber Security | Threat Intelligence | AI Solutions & Automation 7h • Holy Sh*t… this is like turning Claude into a Cybersecurity Godfather."))
        #expect(b.name == "Kenny Felix")
        #expect(b.headline == "Cyber Security | Threat Intelligence | AI Solutions & Automation")
        #expect(b.body.hasPrefix("Holy Sh*t"))

        let c = try #require(LinkedInHeader.split("Paresh Deshmukh • 2nd • 2nd Co-Founder & CEO at BoloSign | Angel Investor | BITS Pilani 2w • 24,000+ new users in 5 weeks."))
        #expect(c.name == "Paresh Deshmukh")
        #expect(c.body == "24,000+ new users in 5 weeks.")

        #expect(LinkedInHeader.split("Just a plain post with no header at all.") == nil)
    }

    @Test("Ingest cleans the LinkedIn header and leaves X posts alone")
    func ingestCleans() {
        let (store, dir) = makeStore(jevKey: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        store.ingestBookmarks([
            payload("1", "Status is offline Ram Maheshwari • 2nd • 2nd Developer Advocate 3d • OMG… they cooked a 0.5 MB alternative."),
            payload("2", "Ana • 2nd • loved this 3d • not linkedin", platform: .x),
        ])
        let li = store.bookmarks.first { $0.postId == "1" }
        #expect(li?.authorName == "Ram Maheshwari")
        #expect(li?.authorHandle == "Developer Advocate")
        #expect(li?.rawText == "OMG… they cooked a 0.5 MB alternative.")
        #expect(store.bookmarks.first { $0.postId == "2" }?.rawText == "Ana • 2nd • loved this 3d • not linkedin")
    }

    @Test("Jev answers become topic tags at or above the threshold, in topic order")
    func parsesTopics() {
        let reply = #"{"answers":{"topic_jobs":{"noul":0.9},"topic_ai":{"noul":0.6},"topic_marketing":{"noul":0.59}}}"#
        #expect(BookmarkTagger.parseTopics(Data(reply.utf8)) == ["AI", "Jobs"])
        #expect(BookmarkTagger.parseTopics(Data("{}".utf8)) == nil)
        let body = BookmarkTagger.requestBody(for: BookmarkItem(platform: .x, postId: "1", postUrl: "", authorName: "A", authorHandle: "@a", rawText: "hi"))
        #expect((body["questions"] as? [String: Any])?.count == BookmarkTopic.allCases.count)
    }

    @Test("Untagged bookmarks get one Jev call each; a failure pauses tagging for 10 minutes")
    func tagsAndBacksOff() async {
        let (store, dir) = makeStore(jevKey: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        store.ingestBookmarks([payload("1", "We are hiring AI engineers"), payload("2", "Another post")])
        FakeJev.calls = 0
        FakeJev.status = 200
        FakeJev.body = #"{"answers":{"topic_jobs":{"noul":0.95},"topic_ai":{"noul":0.8}}}"#
        let now = Date()

        #expect(await store.tagUntaggedBookmarks(session: session(), now: now) == 2)
        #expect(FakeJev.calls == 2)
        #expect(store.bookmarks.allSatisfy { $0.topics == ["AI", "Jobs"] })
        #expect(store.usage.jevEvalsToday >= 2)

        // Already tagged: no more calls.
        #expect(await store.tagUntaggedBookmarks(session: session(), now: now) == 0)
        #expect(FakeJev.calls == 2)

        store.ingestBookmarks([payload("3", "Third")])
        FakeJev.status = 500
        #expect(await store.tagUntaggedBookmarks(session: session(), now: now) == 0)
        #expect(FakeJev.calls == 3)
        FakeJev.status = 200
        #expect(await store.tagUntaggedBookmarks(session: session(), now: now.addingTimeInterval(60)) == 0)
        #expect(FakeJev.calls == 3)
        #expect(await store.tagUntaggedBookmarks(session: session(), now: now.addingTimeInterval(601)) == 1)
    }

    @Test("Without a Jev key nothing is called")
    func noKey() async {
        let (store, dir) = makeStore(jevKey: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        store.ingestBookmarks([payload("1", "post")])
        FakeJev.calls = 0
        #expect(await store.tagUntaggedBookmarks(session: session()) == 0)
        #expect(FakeJev.calls == 0)
    }
}
