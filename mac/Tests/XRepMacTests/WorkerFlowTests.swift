import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Worker bridge full flow", .serialized)
struct WorkerFlowTests {
    private func request(_ method: String, _ path: String, body: String = "") -> String {
        "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    private func jsonBody(_ data: Data) -> [String: Any] {
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "\r\n\r\n") else { return [:] }
        let payload = Data(text[start.upperBound...].utf8)
        return (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
    }

    @Test("dispatch, warning, pause, health, then resume after the cooldown")
    func fullFlow() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-flow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        let bridge = LocalBridgeServer(port: 0, store: store)

        // 1. A job is queued and the worker picks it up.
        let first = ExtensionJob(accountId: "acc", accountLabel: "Test", platform: .x, action: .publishPost, text: "hi", dryRun: true)
        store.jobs.insert(first, at: 0)
        let pickup = jsonBody(await bridge.routeRequest(raw: request("GET", "/jobs/pending")))
        let picked = (pickup["jobs"] as? [[String: Any]]) ?? []
        #expect(picked.count == 1)
        #expect(picked.first?["id"] as? String == first.id)

        // 2. The worker reports X's rate limit as a strike.
        let body = #"{"ok":false,"message":"Rate limit hit","reason":"rate_limited"}"#
        _ = await bridge.routeRequest(raw: request("POST", "/jobs/\(first.id)/result", body: body))
        #expect(store.safety.strikes == 1)

        // 3. Dispatch stops, and /health tells the worker about the pause.
        let second = ExtensionJob(accountId: "acc", accountLabel: "Test", platform: .x, action: .publishPost, text: "again", dryRun: true)
        store.jobs.insert(second, at: 0)
        let paused = jsonBody(await bridge.routeRequest(raw: request("GET", "/jobs/pending")))
        #expect((paused["jobs"] as? [[String: Any]])?.isEmpty == true)
        let health = jsonBody(await bridge.routeRequest(raw: request("GET", "/health")))
        #expect(health["paused"] as? Bool == true)
        #expect((health["pauseMessage"] as? String)?.contains("strike 1") == true)

        // 4. After the cooldown, the queued job is handed out again.
        store.safety = SafetyState(
            strikes: 1,
            lastStrikeAt: Date().addingTimeInterval(-100 * 3600),
            cooldownUntil: Date().addingTimeInterval(-3600)
        )
        let resumed = jsonBody(await bridge.routeRequest(raw: request("GET", "/jobs/pending")))
        #expect((resumed["jobs"] as? [[String: Any]])?.count == 1)
        let health2 = jsonBody(await bridge.routeRequest(raw: request("GET", "/health")))
        #expect(health2["paused"] as? Bool == false)
    }
}
