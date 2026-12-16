import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Key tests and balances", .serialized)
struct KeyChecksTests {
    private func makeStore(_ keys: [String: String]) -> (AppStateStore, FakeZernio, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-keys-\(UUID().uuidString)")
        let secrets = MemorySecretStore()
        for (k, v) in keys { secrets.set(k, v) }
        let store = AppStateStore(baseDir: tmp, secrets: secrets)
        let fake = FakeZernio()
        store.zernioTransport = fake.transport
        return (store, fake, tmp)
    }

    @Test("Monid: a working key shows the user and the balance, without a paid run")
    func monidBalance() async {
        let (store, fake, tmp) = makeStore([KeyChecks.monidKeyName: "monid_live_x"])
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /v1/auth/whoami", #"{"user":{"userId":"u1","username":"sedhu"}}"#)
        fake.reply("GET /v1/wallet/balance", #"{"balance":{"value":2.85,"currency":"USD"},"held":{"value":0.1,"currency":"USD"}}"#)
        #expect(await store.testMonid() == "Connected · Monid as sedhu · Balance $2.85 ($0.10 held)")
        #expect(fake.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer monid_live_x" })
        #expect(fake.routes == ["GET /v1/auth/whoami", "GET /v1/wallet/balance"])
    }

    @Test("Monid: a rejected key and an empty wallet are named")
    func monidFailures() async {
        let (store, fake, tmp) = makeStore([KeyChecks.monidKeyName: "bad"])
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /v1/auth/whoami", 401, #"{"code":"unauthorized","message":"Invalid API key"}"#)
        #expect(await store.testMonid() == "Monid test failed: Key not accepted (401)")
        let (empty, _, tmp2) = makeStore([:])
        defer { try? FileManager.default.removeItem(at: tmp2) }
        #expect(await empty.testMonid() == "No Monid key saved. Save a key first.")
    }

    @Test("Exa: one lite search with the key header; out of credit is named")
    func exa() async throws {
        let (store, fake, tmp) = makeStore([KeyChecks.exaKeyName: "exa_k"])
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("POST /search", #"{"results":[],"costDollars":{"total":0.004}}"#)
        #expect(await store.testExa() == "Connected · Exa · this test cost $0.0040 · balance: see dashboard.exa.ai")
        let req = try #require(fake.requests.first)
        #expect(req.value(forHTTPHeaderField: "x-api-key") == "exa_k")
        let body = try #require(JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        #expect(body["numResults"] as? Int == 1)
        fake.reply("POST /search", 402, #"{"error":"Insufficient credits"}"#)
        #expect(await store.testExa() == "Exa test failed: Out of credit or balance (402)")
    }

    @Test("Zernio test adds the balance when the workspace has one, and still works when it does not")
    func zernioBalance() async {
        let (store, fake, tmp) = makeStore([AppStateStore.zernioKeyName: "sk"])
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", #"{"accounts":[{"_id":"zx1","platform":"twitter","username":"imsedhu","isActive":true}]}"#)
        fake.reply("GET /api/v1/balance", #"{"balanceBilling":true,"totalBalanceCents":1234}"#)
        #expect(await store.testZernio(.x) == "Connected · X @imsedhu · Balance $12.34")
        fake.reply("GET /api/v1/balance", 404, #"{"error":"not found"}"#)
        #expect(await store.testZernio(.x) == "Connected · X @imsedhu")
    }

    @Test("Balance parsing: cents or dollars, top level or nested")
    func parseBalance() {
        #expect(ZernioClient.parseBalance(["balanceCents": 500]) == 5)
        #expect(ZernioClient.parseBalance(["balance": ["totalBalanceCents": 250]]) == 2.5)
        #expect(ZernioClient.parseBalance(["data": ["balance": 7.5]]) == 7.5)
        #expect(ZernioClient.parseBalance(["balanceBilling": true]) == nil)
    }
}
