import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Reply drafter: budget, typed-reply record and daily reset", .serialized)
struct ReplyDrafterBridgeTests {
    private func makeStore() -> AppStateStore {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-reply-\(UUID().uuidString)")
        return AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
    }

    /// One X account with a cap of 2 replies a day, and one LinkedIn company page with a cap of 3.
    private func seedAccounts(_ store: AppStateStore) -> (x: String, page: String) {
        let x = SocialAccountProfile(platform: .x, label: "X · Me", targetHandleOrUrl: "@me", dailyReplyCap: 2)
        let page = SocialAccountProfile(
            platform: .linkedin, kind: .companyPage, label: "LinkedIn · Company page",
            targetHandleOrUrl: "https://www.linkedin.com/company/acme/admin/", dailyReplyCap: 3
        )
        store.accounts = [x, page]
        return (x.id, page.id)
    }

    private func request(_ method: String, _ path: String, body: String = "") -> String {
        "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    private func jsonBody(_ data: Data) -> [String: Any] {
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "\r\n\r\n") else { return [:] }
        let payload = Data(text[start.upperBound...].utf8)
        return (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
    }

    private func statusLine(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
    }

    @Test("budget lists every account with its cap, including the LinkedIn company page")
    func budgetListsAccounts() {
        let store = makeStore()
        let ids = seedAccounts(store)
        let budgets = store.replyBudgets()
        #expect(budgets.count == 2)
        let page = budgets.first { $0.id == ids.page }
        let xAccount = budgets.first { $0.id == ids.x }
        #expect(page?.kind == .companyPage)
        #expect(page?.dailyReplyCap == 3)
        #expect(xAccount?.platform == .x)
        #expect(xAccount?.repliesSentToday == 0)
    }

    @Test("typed replies count up and stop at the daily cap")
    func countsUpToCap() {
        let store = makeStore()
        let ids = seedAccounts(store)
        let now = Date()
        #expect(store.recordTypedReply(accountId: ids.x, now: now) == .recorded(remaining: 1))
        #expect(store.recordTypedReply(accountId: ids.x, now: now) == .recorded(remaining: 0))
        #expect(store.recordTypedReply(accountId: ids.x, now: now) == .overCap)
        #expect(store.accounts.first { $0.id == ids.x }?.repliesSentToday == 2)
    }

    @Test("typed replies are refused during a platform cooldown and nothing is counted")
    func refusedDuringCooldown() {
        let store = makeStore()
        let ids = seedAccounts(store)
        let now = Date()
        store.safety = SafetyState(strikes: 1, lastStrikeAt: now, cooldownUntil: now.addingTimeInterval(3600))
        let result = store.recordTypedReply(accountId: ids.x, now: now)
        if case .paused = result {} else { Issue.record("expected paused, got \(result)") }
        #expect(store.accounts.first { $0.id == ids.x }?.repliesSentToday == 0)
    }

    @Test("an unknown account is refused")
    func unknownAccount() {
        let store = makeStore()
        _ = seedAccounts(store)
        #expect(store.recordTypedReply(accountId: "nope") == .unknownAccount)
    }

    @Test("counters reset on a new calendar day")
    func dailyReset() {
        let store = makeStore()
        let ids = seedAccounts(store)
        let today = Date()
        let tomorrow = today.addingTimeInterval(26 * 3600)
        _ = store.recordTypedReply(accountId: ids.x, now: today)
        _ = store.recordTypedReply(accountId: ids.x, now: today)
        #expect(store.recordTypedReply(accountId: ids.x, now: today) == .overCap)
        #expect(store.recordTypedReply(accountId: ids.x, now: tomorrow) == .recorded(remaining: 1))
    }

    @Test("GET /accounts/reply-budget returns the accounts and pause state")
    func budgetRoute() async {
        let store = makeStore()
        _ = seedAccounts(store)
        let bridge = LocalBridgeServer(port: 0, store: store)
        let raw = await bridge.routeRequest(raw: request("GET", "/accounts/reply-budget"))
        #expect(statusLine(raw) == "HTTP/1.1 200 OK")
        let body = jsonBody(raw)
        #expect(body["paused"] as? Bool == false)
        #expect((body["accounts"] as? [[String: Any]])?.count == 2)
    }

    @Test("POST /drafts/typed records a reply, then returns 409 at the cap")
    func typedRoute() async {
        let store = makeStore()
        let ids = seedAccounts(store)
        let bridge = LocalBridgeServer(port: 0, store: store)
        let body = "{\"accountId\":\"\(ids.x)\",\"platform\":\"x\",\"postUrl\":\"https://x.com/a/status/1\",\"charCount\":40}"
        let first = await bridge.routeRequest(raw: request("POST", "/drafts/typed", body: body))
        #expect(statusLine(first) == "HTTP/1.1 200 OK")
        _ = await bridge.routeRequest(raw: request("POST", "/drafts/typed", body: body))
        let capped = await bridge.routeRequest(raw: request("POST", "/drafts/typed", body: body))
        #expect(statusLine(capped) == "HTTP/1.1 409 Conflict")
        #expect(jsonBody(capped)["reason"] as? String == "cap")
    }

    @Test("POST /drafts/typed returns 409 paused during a cooldown and 404 for an unknown account")
    func typedRouteRefusals() async {
        let store = makeStore()
        let ids = seedAccounts(store)
        let bridge = LocalBridgeServer(port: 0, store: store)
        let now = Date()
        store.safety = SafetyState(strikes: 1, lastStrikeAt: now, cooldownUntil: now.addingTimeInterval(3600))
        let paused = await bridge.routeRequest(
            raw: request("POST", "/drafts/typed", body: "{\"accountId\":\"\(ids.x)\"}")
        )
        #expect(statusLine(paused) == "HTTP/1.1 409 Conflict")
        #expect(jsonBody(paused)["reason"] as? String == "paused")

        store.safety = SafetyState()
        let unknown = await bridge.routeRequest(
            raw: request("POST", "/drafts/typed", body: "{\"accountId\":\"missing\"}")
        )
        #expect(statusLine(unknown) == "HTTP/1.1 404 Not Found")
    }
}
