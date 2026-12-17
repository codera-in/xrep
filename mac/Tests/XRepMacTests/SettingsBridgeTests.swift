import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Extension settings on the Mac app, and bridge origin guard", .serialized)
struct SettingsBridgeTests {
    /// The bridge holds its store weakly, so the fixture keeps both alive for the whole test.
    struct Fixture {
        let bridge: LocalBridgeServer
        let store: AppStateStore
    }

    private func makeFixture() -> Fixture {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-settings-\(UUID().uuidString)")
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        return Fixture(bridge: LocalBridgeServer(port: 0, store: store), store: store)
    }

    private func request(_ method: String, _ path: String, body: String = "", origin: String? = nil) -> String {
        let originLine = origin.map { "Origin: \($0)\r\n" } ?? ""
        return "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:4789\r\n\(originLine)Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    private func statusLine(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
    }

    private func bodyObject(_ data: Data) -> [String: Any] {
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "\r\n\r\n") else { return [:] }
        let payload = Data(text[start.upperBound...].utf8)
        return (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
    }

    private let extensionOrigin = "chrome-extension://abcdefghijklmnop"

    @Test("GET /settings returns no settings before anything is saved, only the key flags")
    func emptyByDefault() async {
        let fx = makeFixture()
        let res = await fx.bridge.routeRequest(raw: request("GET", "/settings", origin: extensionOrigin))
        #expect(statusLine(res) == "HTTP/1.1 200 OK")
        let keys = bodyObject(res)["keysSaved"] as? [String: Bool]
        #expect(keys == ["anthropicApiKey": false, "typesafeApiKey": false])
        #expect(bodyObject(res).count == 1)
        _ = fx.store
    }

    @Test("PUT /settings saves the object and GET returns it")
    func roundTrip() async {
        let fx = makeFixture()
        let body = "{\"claudeModel\":\"claude-haiku-4-5\",\"engagement\":{\"followBackEnabled\":false}}"
        let put = await fx.bridge.routeRequest(raw: request("PUT", "/settings", body: body, origin: extensionOrigin))
        #expect(statusLine(put) == "HTTP/1.1 200 OK")

        let got = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/settings", origin: extensionOrigin)))
        #expect(got["claudeModel"] as? String == "claude-haiku-4-5")
        let engagement = got["engagement"] as? [String: Any]
        #expect(engagement?["followBackEnabled"] as? Bool == false)
        _ = fx.store
    }

    @Test("PUT /settings rejects a body that is not a JSON object")
    func rejectsNonObject() async {
        let fx = makeFixture()
        let res = await fx.bridge.routeRequest(raw: request("PUT", "/settings", body: "[1,2,3]", origin: extensionOrigin))
        #expect(statusLine(res) == "HTTP/1.1 400 Bad Request")
        _ = fx.store
    }

    @Test("PUT /settings rejects a body over 256 KB")
    func rejectsOversized() async {
        let fx = makeFixture()
        let big = "{\"blob\":\"" + String(repeating: "a", count: 300_000) + "\"}"
        let res = await fx.bridge.routeRequest(raw: request("PUT", "/settings", body: big, origin: extensionOrigin))
        #expect(statusLine(res) == "HTTP/1.1 400 Bad Request")
        _ = fx.store
    }

    @Test("a web page origin is refused on every route, including reads of the settings")
    func webOriginRefused() async {
        let fx = makeFixture()
        let read = await fx.bridge.routeRequest(raw: request("GET", "/settings", origin: "https://x.com"))
        #expect(statusLine(read) == "HTTP/1.1 403 Forbidden")

        let write = await fx.bridge.routeRequest(raw: request("PUT", "/settings", body: "{}", origin: "https://evil.example"))
        #expect(statusLine(write) == "HTTP/1.1 403 Forbidden")

        let preflight = await fx.bridge.routeRequest(raw: request("OPTIONS", "/settings", origin: "https://x.com"))
        #expect(statusLine(preflight) == "HTTP/1.1 403 Forbidden")
        _ = fx.store
    }

    @Test("requests with no origin (local tools) and the extension origin are allowed")
    func noOriginAndExtensionAllowed() async {
        let fx = makeFixture()
        let local = await fx.bridge.routeRequest(raw: request("GET", "/health"))
        #expect(statusLine(local) == "HTTP/1.1 200 OK")
        let ext = await fx.bridge.routeRequest(raw: request("GET", "/health", origin: extensionOrigin))
        #expect(statusLine(ext) == "HTTP/1.1 200 OK")
        _ = fx.store
    }

    @Test("GET /logs returns the last lines of the debug log, capped; web pages are refused")
    func logsTail() async {
        let fx = makeFixture()
        for i in 1...5 { fx.store.log(level: .info, source: "Test", message: "line \(i)") }

        let last2 = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/logs?tail=2")))
        let lines = last2["lines"] as? [String] ?? []
        #expect(lines.count == 2)
        #expect(lines.last?.hasSuffix("Test: line 5") == true)
        #expect(lines.first?.hasSuffix("Test: line 4") == true)

        let all = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/logs?tail=100000")))
        #expect((all["lines"] as? [String])?.count ?? 0 <= LocalBridgeServer.logTailMax)

        let web = await fx.bridge.routeRequest(raw: request("GET", "/logs", origin: "https://example.com"))
        #expect(statusLine(web) == "HTTP/1.1 403 Forbidden")
    }

    @Test("GET /checkin gives the popup the Zernio check-in's real last and next times")
    func checkInStatus() async throws {
        let fx = makeFixture()
        #expect(fx.store.saveExtensionSettings(Data(#"{"dailyPost":{"enabled":true,"via":"zernio","windowStart":"19:30","windowEnd":"21:30"}}"#.utf8)))
        let today = AppStateStore.dayKey(Date(), .current)

        // Not decided yet today: the window is still to come.
        var s = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/checkin")))
        #expect(s["via"] as? String == "zernio")
        #expect(s["next"] as? String == "today")
        #expect(s["windowStart"] as? String == "19:30")
        #expect(s["lastAt"] == nil)

        // Scheduled on Zernio: its time.
        let at = Date().addingTimeInterval(3600)
        var job = ExtensionJob(accountId: "x", accountLabel: "Daily check-in", platform: .x, action: .publishPost,
                               text: "hi", dryRun: false, status: .scheduled)
        job.scheduledFor = at
        fx.store.jobs = [job]
        fx.store.config.checkInDay = today
        fx.store.config.checkInDays = [today]
        s = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/checkin")))
        #expect(s["next"] as? String == "scheduled")
        #expect(s["nextAt"] as? Int == Int((at.timeIntervalSince1970 * 1000).rounded()))

        // Posted: last time and link; next is tomorrow.
        fx.store.jobs[0].status = .completed
        fx.store.jobs[0].postUrl = "https://x.com/imsedhu/status/1"
        fx.store.jobs[0].updatedAt = Date()
        s = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/checkin")))
        #expect(s["next"] as? String == "tomorrow")
        #expect(s["lastUrl"] as? String == "https://x.com/imsedhu/status/1")
        #expect(s["lastAt"] as? Int != nil)

        // Skipped today for the 4–5 days a week cadence.
        fx.store.config.checkInDays = []
        s = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/checkin")))
        #expect(s["next"] as? String == "rest")
    }
}
