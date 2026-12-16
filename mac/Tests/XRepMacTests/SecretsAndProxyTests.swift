import Foundation
import Testing
@testable import XRepMacCore

/// Stands in for api.anthropic.com and api.typesafe.ai. Records each request and returns a canned reply.
final class FakeUpstream: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var responseBody = "{\"content\":[{\"type\":\"text\",\"text\":\"hi\"}],\"usage\":{\"input_tokens\":11,\"output_tokens\":3}}"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        FakeUpstream.requests.append(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: FakeUpstream.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(FakeUpstream.responseBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
@Suite("Secrets stay in the Keychain; the Claude and Jev calls go through the Mac app", .serialized)
struct SecretsAndProxyTests {
    struct Fixture {
        let bridge: LocalBridgeServer
        let store: AppStateStore
        let secrets: MemorySecretStore
        let dir: URL
    }

    private func makeFixture() -> Fixture {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-secrets-\(UUID().uuidString)")
        let secrets = MemorySecretStore()
        let store = AppStateStore(baseDir: dir, secrets: secrets)
        let bridge = LocalBridgeServer(port: 0, store: store)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeUpstream.self]
        bridge.upstream = URLSession(configuration: config)
        FakeUpstream.requests = []
        FakeUpstream.status = 200
        return Fixture(bridge: bridge, store: store, secrets: secrets, dir: dir)
    }

    private func request(_ method: String, _ path: String, body: String = "", origin: String? = "chrome-extension://abc") -> String {
        let originLine = origin.map { "Origin: \($0)\r\n" } ?? ""
        return "\(method) \(path) HTTP/1.1\r\nHost: 127.0.0.1:4789\r\n\(originLine)Content-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    private func statusLine(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
    }

    private func bodyText(_ data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "\r\n\r\n") else { return "" }
        return String(text[start.upperBound...])
    }

    private func bodyObject(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(bodyText(data).utf8))) as? [String: Any] ?? [:]
    }

    private let validClaude = "{\"model\":\"claude-haiku-4-5\",\"max_tokens\":200,\"system\":\"be brief\",\"messages\":[{\"role\":\"user\",\"content\":\"hello\"}]}"

    @Test("a key saved through PUT /settings goes to the secret store, not the settings file or GET /settings")
    func keyMovesToSecrets() async throws {
        let fx = makeFixture()
        let body = "{\"anthropicApiKey\":\"sk-ant-secret\",\"claudeModel\":\"claude-haiku-4-5\"}"
        _ = await fx.bridge.routeRequest(raw: request("PUT", "/settings", body: body))

        #expect(fx.secrets.value("anthropicApiKey") == "sk-ant-secret")
        let file = try String(contentsOf: fx.dir.appendingPathComponent("extension-settings.json"), encoding: .utf8)
        #expect(!file.contains("sk-ant-secret"))
        let got = bodyObject(await fx.bridge.routeRequest(raw: request("GET", "/settings")))
        #expect(got["anthropicApiKey"] == nil)
        #expect(got["claudeModel"] as? String == "claude-haiku-4-5")
    }

    @Test("an empty key in a save does not erase the stored key")
    func emptyKeyKeepsStored() async {
        let fx = makeFixture()
        fx.secrets.set("anthropicApiKey", "sk-ant-kept")
        _ = await fx.bridge.routeRequest(raw: request("PUT", "/settings", body: "{\"anthropicApiKey\":\"\"}"))
        #expect(fx.secrets.value("anthropicApiKey") == "sk-ant-kept")
    }

    @Test("a settings file from before this change is migrated: its key moves to the secret store")
    func migratesOldFile() async throws {
        let fx = makeFixture()
        try FileManager.default.createDirectory(at: fx.dir, withIntermediateDirectories: true)
        try Data("{\"anthropicApiKey\":\"sk-ant-old\",\"niches\":[\"a\"]}".utf8)
            .write(to: fx.dir.appendingPathComponent("extension-settings.json"))

        _ = fx.store.extensionSettingsData()

        #expect(fx.secrets.value("anthropicApiKey") == "sk-ant-old")
        let file = try String(contentsOf: fx.dir.appendingPathComponent("extension-settings.json"), encoding: .utf8)
        #expect(!file.contains("sk-ant-old"))
        #expect(file.contains("niches"))
    }

    @Test("POST /claude/messages without a saved key is refused with a reason, and nothing is sent upstream")
    func noKeyRefused() async {
        let fx = makeFixture()
        let res = await fx.bridge.routeRequest(raw: request("POST", "/claude/messages", body: validClaude))
        #expect(statusLine(res) == "HTTP/1.1 409 Conflict")
        #expect(bodyObject(res)["reason"] as? String == "no_key")
        #expect(FakeUpstream.requests.isEmpty)
    }

    @Test("POST /claude/messages forwards with the Keychain key, returns the reply, and counts the tokens")
    func forwardsClaude() async {
        let fx = makeFixture()
        fx.secrets.set("anthropicApiKey", "sk-ant-live")
        let res = await fx.bridge.routeRequest(raw: request("POST", "/claude/messages", body: validClaude))

        #expect(statusLine(res) == "HTTP/1.1 200 OK")
        #expect(bodyObject(res)["content"] != nil)
        let sent = FakeUpstream.requests.first
        #expect(sent?.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(sent?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-live")
        #expect(fx.store.usage.anthropicInputTokensToday == 11)
        #expect(fx.store.usage.anthropicOutputTokensToday == 3)
    }

    @Test("POST /claude/messages refuses a model outside the allowed list and an oversized max_tokens")
    func claudeValidation() async {
        let fx = makeFixture()
        fx.secrets.set("anthropicApiKey", "sk-ant-live")
        let badModel = validClaude.replacingOccurrences(of: "claude-haiku-4-5", with: "claude-unknown-9")
        let bad = await fx.bridge.routeRequest(raw: request("POST", "/claude/messages", body: badModel))
        #expect(statusLine(bad) == "HTTP/1.1 400 Bad Request")

        let huge = validClaude.replacingOccurrences(of: "\"max_tokens\":200", with: "\"max_tokens\":50000")
        let tooBig = await fx.bridge.routeRequest(raw: request("POST", "/claude/messages", body: huge))
        #expect(statusLine(tooBig) == "HTTP/1.1 400 Bad Request")
        #expect(FakeUpstream.requests.isEmpty)
    }

    @Test("an upstream error is passed back with its status, not reported as a success")
    func upstreamErrorPassedThrough() async {
        let fx = makeFixture()
        fx.secrets.set("anthropicApiKey", "sk-ant-live")
        FakeUpstream.status = 429
        FakeUpstream.responseBody = "{\"error\":\"rate limited\"}"
        let res = await fx.bridge.routeRequest(raw: request("POST", "/claude/messages", body: validClaude))
        #expect(statusLine(res) != "HTTP/1.1 200 OK")
        #expect(bodyText(res).contains("rate limited"))
    }

    @Test("POST /jev/systemone uses the Keychain Jev key as a bearer token and is refused without one")
    func jevProxy() async {
        let fx = makeFixture()
        let body = "{\"input\":\"post text\"}"
        let none = await fx.bridge.routeRequest(raw: request("POST", "/jev/systemone", body: body))
        #expect(statusLine(none) == "HTTP/1.1 409 Conflict")
        #expect(FakeUpstream.requests.isEmpty)

        fx.secrets.set("typesafeApiKey", "ts_live")
        _ = await fx.bridge.routeRequest(raw: request("POST", "/jev/systemone", body: body))
        let sent = FakeUpstream.requests.first
        #expect(sent?.url?.absoluteString == "https://api.typesafe.ai/v1/systemone")
        #expect(sent?.value(forHTTPHeaderField: "Authorization") == "Bearer ts_live")
    }

    @Test("requests from web pages cannot reach the proxy either")
    func proxyNeedsExtensionOrigin() async {
        let fx = makeFixture()
        fx.secrets.set("anthropicApiKey", "sk-ant-live")
        let res = await fx.bridge.routeRequest(raw: request("POST", "/claude/messages", body: validClaude, origin: "https://x.com"))
        #expect(statusLine(res) == "HTTP/1.1 403 Forbidden")
        #expect(FakeUpstream.requests.isEmpty)
    }
}
