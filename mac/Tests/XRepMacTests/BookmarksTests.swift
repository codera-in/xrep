import Foundation
import Testing
@testable import XRepMacCore

private final class InMemorySecrets: SecretStore {
    var map: [String: String] = [:]
    func value(_ name: String) -> String { map[name] ?? "" }
    func set(_ name: String, _ value: String) { map[name] = value }
}

@Suite("Bookmark collector store, enricher, and bridge")
struct BookmarksTests {
    @Test("Ingests and deduplicates bookmarks by platform and postId, persisting to bookmarks.json")
    @MainActor
    func ingestAndDeduplicate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-bm-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AppStateStore(baseDir: dir, secrets: InMemorySecrets())
        let first = store.ingestBookmarks([
            BookmarkIngestPayload(
                platform: .x,
                postId: "12345",
                postUrl: "https://x.com/user/status/12345",
                authorName: "Alice",
                authorHandle: "@alice",
                rawText: "SQLite FTS5 is all you need for local search.",
                externalLinks: ["https://sqlite.org/fts5.html"]
            ),
            BookmarkIngestPayload(
                platform: .x,
                postId: "12345",
                postUrl: "https://x.com/user/status/12345",
                authorName: "Alice",
                authorHandle: "@alice",
                rawText: "Duplicate in same batch"
            ),
            BookmarkIngestPayload(
                platform: .linkedin,
                postId: "li-999",
                postUrl: "https://www.linkedin.com/feed/update/urn:li:activity:999/",
                authorName: "Bob",
                authorHandle: "Founder",
                rawText: "Reverse trials beat hard paywalls."
            ),
        ])

        #expect(first.added == 2)
        #expect(first.skipped == 1)
        #expect(store.bookmarks.count == 2)

        // Reload from disk
        let reloaded = AppStateStore(baseDir: dir, secrets: InMemorySecrets())
        #expect(reloaded.bookmarks.count == 2)
        #expect(reloaded.knownBookmarkPostIds(platform: .x) == ["12345"])
    }

    @Test("Parses Claude enrichment JSON even with code fences")
    func parseEnrichment() {
        let raw = """
        ```json
        [
          {
            "id": "x:12345",
            "category": "Engineering",
            "intent": "To Try",
            "tags": ["#sqlite", "Local-First", "search"],
            "summary": "Use SQLite FTS5 for fast local search.",
            "takeaway": "Index bookmarks locally without a vector DB."
          }
        ]
        ```
        """
        let parsed = BookmarkEnricher.parseEnrichmentJSON(raw)
        #expect(parsed.count == 1)
        #expect(parsed[0].id == "x:12345")
        #expect(parsed[0].category == "Engineering")
        #expect(parsed[0].intent == .toTry)
        #expect(parsed[0].tags == ["sqlite", "local-first", "search"])
    }

    @Test("Bridge POST /bookmarks/ingest and GET /bookmarks/status round-trip")
    @MainActor
    func bridgeRoutes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-bm-bridge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = AppStateStore(baseDir: dir, secrets: InMemorySecrets())
        let server = LocalBridgeServer(port: 0, store: store)

        let ingestBody = """
        {"items":[{"platform":"x","postId":"777","postUrl":"https://x.com/a/status/777","authorName":"A","authorHandle":"@a","rawText":"Hello bookmarks"}]}
        """
        let ingestRaw = "POST /bookmarks/ingest HTTP/1.1\r\nHost: 127.0.0.1:4789\r\nContent-Length: \(ingestBody.utf8.count)\r\n\r\n\(ingestBody)"
        let ingestResp = await server.routeRequest(raw: ingestRaw)
        let ingestStr = String(data: ingestResp, encoding: .utf8) ?? ""
        #expect(ingestStr.contains("200 OK"))
        #expect(ingestStr.contains("\"added\":1"))

        let statusRaw = "GET /bookmarks/status?platform=x HTTP/1.1\r\nHost: 127.0.0.1:4789\r\n\r\n"
        let statusResp = await server.routeRequest(raw: statusRaw)
        let statusStr = String(data: statusResp, encoding: .utf8) ?? ""
        #expect(statusStr.contains("200 OK"))
        #expect(statusStr.contains("\"total\":1"))
        #expect(statusStr.contains("777"))
    }
}
