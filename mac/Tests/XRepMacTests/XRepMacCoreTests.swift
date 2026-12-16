import Foundation
import Testing
@testable import XRepMacCore

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else { return }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("XRepMacCore Tests", .serialized)
struct XRepMacCoreTests {
    private func makeMockSession(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> URLSession {
        MockURLProtocol.handler = { req in
            let (code, obj) = try handler(req)
            let data = try (obj as? Data) ?? JSONSerialization.data(withJSONObject: obj)
            let resp = HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
            return (resp, data)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    @Test("Redacts secrets, detects tech stacks, and parses git reflog + repos")
    func redactAndCollectRepos() throws {
        #expect(GitAndClaudeReader.redactSecrets("") == "")
        let raw = """
        ANTHROPIC_API_KEY=sk-ant-api03-secretvalue12345
        Authorization: Bearer mysecrettokenvalue12345
        ghp_1234567890abcdef1234567890abcdef
        """
        let clean = GitAndClaudeReader.redactSecrets(raw)
        #expect(!clean.contains("secretvalue12345"))
        #expect(!clean.contains("mysecrettokenvalue12345"))
        #expect(!clean.contains("ghp_1234567890"))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-repos-\(UUID().uuidString)")
        let repoA = tmp.appendingPathComponent("officekit-mac")
        let gitLogs = repoA.appendingPathComponent(".git/logs")
        try FileManager.default.createDirectory(at: gitLogs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try #"{"dependencies":{"typescript":"5.0","vite":"6.0"},"devDependencies":{"vitest":"2.0"}}"#
            .write(to: repoA.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: repoA.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "".write(to: repoA.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        try "".write(to: repoA.appendingPathComponent("pyproject.toml"), atomically: true, encoding: .utf8)

        let nowTs = Int(Date().timeIntervalSince1970)
        let reflog = """
        0000 1111 Sedhu <s@example.com> \(nowTs - 30 * 86400) +0530\tcommit: old commit
        0000 1111 Sedhu <s@example.com> \(nowTs - 60) +0530\tcommit (initial): init repo
        1111 2222 Sedhu <s@example.com> \(nowTs - 30) +0530\tcommit: feat: add interceptor with sk-ant-secret123456
        """
        try reflog.write(to: gitLogs.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)

        let repos = GitAndClaudeReader.collectRepos(in: tmp, days: 3)
        #expect(repos.count == 1)
        #expect(repos[0].id == "officekit-mac")
        #expect(repos[0].techStack.contains("typescript"))
        #expect(repos[0].techStack.contains("swift"))
        #expect(repos[0].recentCommits.count == 2)
        #expect(repos[0].recentCommits[0].contains("[REDACTED_ANTHROPIC_KEY]"))

        let viaFallback = GitAndClaudeReader.withBookmark(data: nil, fallbackPath: tmp.path) { url in
            GitAndClaudeReader.collectRepos(in: url, days: 3)
        }
        #expect(viaFallback?.count == 1)
        #expect(GitAndClaudeReader.withBookmark(data: nil, fallbackPath: nil) { _ in 1 } == nil)
    }

    @Test("Collects Claude session highlights from jsonl")
    func collectClaudeHighlights() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-mac-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let line1 = #"{"type":"user","message":{"role":"user","content":"Build SwiftUI MenuBar app for X and LinkedIn with sk-ant-secret1234567890"}}"#
        let line2 = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"Add MAS sandbox entitlements and Keychain store"}]}}"#
        let line3 = #"{"type":"assistant","message":{"role":"assistant","content":"Done"}}"#
        try "\(line1)\n\(line2)\n\(line3)\n".write(to: tmp.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)

        let highlights = GitAndClaudeReader.collectClaudeHighlights(in: tmp, days: 3)
        #expect(highlights.count == 2)
        #expect(highlights[0].contains("Build SwiftUI MenuBar app"))
        #expect(!highlights[0].contains("sk-ant-secret1234567890"))

        // Antigravity brain transcript + markdown doc highlights
        let agyBrain = tmp.appendingPathComponent("agy-brain")
        let convDir = agyBrain.appendingPathComponent("conv-1")
        let logsDir = convDir.appendingPathComponent(".system_generated/logs")
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try (#"{"role":"user","text":"Implement LinkedIn Company Pages and Antigravity bridge"}"# + "\n")
            .write(to: logsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        try "# Walkthrough: XRepMac Control Plane\nBuilt it.\n"
            .write(to: convDir.appendingPathComponent("walkthrough.md"), atomically: true, encoding: .utf8)

        let agyHighlights = GitAndClaudeReader.collectAntigravityHighlights(in: agyBrain, days: 3)
        #expect(agyHighlights.contains { $0.contains("[Antigravity] Implement LinkedIn Company Pages") })
        #expect(agyHighlights.contains { $0.contains("[Antigravity Doc] # Walkthrough: XRepMac") })
    }

    @Test("Models, KeychainStore, and ClaudeService generation + token cost")
    func modelsKeychainAndClaude() async throws {
        for p in SocialPlatform.allCases { _ = p.label }
        for k in AccountKind.allCases { _ = k.label }
        for f in PostFormat.allCases { _ = f.label; _ = f.driver }
        for a in StudioAgentId.allCases { _ = a.title; _ = a.scheduleBadge; _ = a.whatItSends; _ = a.actionLine }


        #expect(ClaudeService.estimateAnthropicUsd(model: "claude-sonnet-4-6", inputTokens: 1_000_000, outputTokens: 0) == 3.0)
        #expect(ClaudeService.estimateAnthropicUsd(model: "claude-haiku-4-5", inputTokens: 1_000_000, outputTokens: 0) == 0.80)

        let hooksSession = makeMockSession { _ in
            (200, [
                "content": [["type": "text", "text": #"["Hook A","Hook B"]"#]],
                "usage": ["input_tokens": 120, "output_tokens": 45],
            ])
        }
        let hooksRes = try await ClaudeService.generateHooks(
            apiKey: "sk-ant-test",
            model: "claude-haiku-4-5",
            format: .breakdown,
            context: "MV3",
            session: hooksSession
        )
        #expect(hooksRes.hooks == ["Hook A", "Hook B"])
        #expect(hooksRes.inputTokens == 120)

        let fallbackHooksSession = makeMockSession { _ in
            (200, ["content": [["type": "text", "text": "1. First line\n2. Second line"]]])
        }
        let fbHooks = try await ClaudeService.generateHooks(apiKey: "sk-ant-test", model: "", format: .hotTake, context: "X", session: fallbackHooksSession)
        #expect(fbHooks.hooks == ["First line", "Second line"])

        let postSession = makeMockSession { _ in
            (200, [
                "content": [["type": "text", "text": #"{"title":"Swift Bridge","postText":"Native SwiftUI bridge post."}"#]],
                "usage": ["input_tokens": 200, "output_tokens": 80],
            ])
        }
        let xAcc = SocialAccountProfile(platform: .x, kind: .personal, label: "X", targetHandleOrUrl: "@sedhu")
        let liCo = SocialAccountProfile(platform: .linkedin, kind: .companyPage, label: "OfficeKit", targetHandleOrUrl: "https://www.linkedin.com/company/officekit/admin/")
        let liPers = SocialAccountProfile(platform: .linkedin, kind: .personal, label: "LI", targetHandleOrUrl: "https://www.linkedin.com/feed/")

        let r1 = try await ClaudeService.generateAccountPost(apiKey: "sk-ant-test", model: "claude-haiku-4-5", account: xAcc, format: .breakdown, context: "ctx", hook: "Hook A", session: postSession)
        #expect(r1.title == "Swift Bridge")
        let r2 = try await ClaudeService.generateAccountPost(apiKey: "sk-ant-test", model: "claude-haiku-4-5", account: liCo, format: .buildInPublic, context: "ctx", session: postSession)
        #expect(r2.postText == "Native SwiftUI bridge post.")
        let r3 = try await ClaudeService.generateAccountPost(apiKey: "sk-ant-test", model: "claude-haiku-4-5", account: liPers, format: .tutorial, context: "ctx", session: postSession)
        #expect(r3.outputTokens == 80)

        let errSession = makeMockSession { _ in (401, ["error": "bad key"]) }
        await #expect(throws: Error.self) {
            _ = try await ClaudeService.callText(apiKey: "sk-ant-test", model: "claude-haiku-4-5", systemPrompt: "s", userPrompt: "u", session: errSession)
        }
        await #expect(throws: Error.self) {
            _ = try await ClaudeService.callText(apiKey: "", model: "claude-haiku-4-5", systemPrompt: "s", userPrompt: "u", session: errSession)
        }
    }

    @Test("Routes bridge HTTP requests, telemetry, config, isolation, and scheduled drafts")
    @MainActor
    func bridgeConfigTelemetryAndScheduler() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        let officeKitAcc = SocialAccountProfile(
            id: "li-officekit",
            platform: .linkedin,
            kind: .companyPage,
            label: "LinkedIn Page · OfficeKit",
            targetHandleOrUrl: "https://www.linkedin.com/company/officekit/admin/",
            assignedRepos: ["officekit-mac"],
            bio: "Native macOS productivity suite.",
            personaPrompt: "Crisp product updates."
        )
        store.accounts.append(officeKitAcc)
        store.saveAccounts()
        store.config.debugMode = true
        store.saveConfig()
        store.recordAnthropicUsage(inputTokens: 1000, outputTokens: 500)
        #expect(store.usage.totalUsdToday > 0)
        #expect(store.usage.totalUsd30d > 0)

        let (_, src) = store.composeContextString(for: officeKitAcc)
        #expect(src.contains("OfficeKit"))

        let draft = QueuedPostDraft(
            accountId: officeKitAcc.id,
            accountLabel: officeKitAcc.label,
            platform: .linkedin,
            targetUrl: officeKitAcc.targetHandleOrUrl,
            format: .buildInPublic,
            title: "OfficeKit Launch",
            postText: "Shipped faster workspace switching on Apple Silicon.",
            sourceSummary: "Git (officekit-mac)",
            scheduledFor: Date().addingTimeInterval(-30)
        )
        store.drafts.append(draft)
        let jobsBefore = store.jobs.count
        store.processDueScheduledDrafts(now: Date())
        // Unapproved drafts wait for the owner: nothing is sent.
        #expect(store.jobs.count == jobsBefore)
        #expect(store.drafts.count == 1)

        store.markDraftOpenedManually(draft)
        #expect(store.drafts.isEmpty)
        #expect(store.accounts.first(where: { $0.id == "li-officekit" })?.postsSentToday == 1)

        // Still verify LocalBridgeServer job routing unit test
        store.drafts.append(draft)
        store.enqueueBrowserPost(from: draft)

        #expect(store.drafts.isEmpty)
        #expect(store.pendingJobs().count == 1)
        let jobId = store.pendingJobs()[0].id

        let server = LocalBridgeServer(port: 4799, store: store)
        let optRes = await server.routeRequest(raw: "OPTIONS /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        #expect((String(data: optRes, encoding: .utf8) ?? "").contains("204 No Content"))

        let healthRes = await server.routeRequest(raw: "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        #expect((String(data: healthRes, encoding: .utf8) ?? "").contains("200 OK"))

        let ctxRes = await server.routeRequest(raw: "GET /context?days=3 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        #expect((String(data: ctxRes, encoding: .utf8) ?? "").contains("repos"))

        let cfgRes = await server.routeRequest(raw: "GET /config HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        let cfgText = String(data: cfgRes, encoding: .utf8) ?? ""
        #expect(cfgText.contains("debugMode"))
        #expect(!cfgText.contains("discoverySource"))  // filters live only in the settings file

        let notFoundRes = await server.routeRequest(raw: "GET /unknown HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        #expect((String(data: notFoundRes, encoding: .utf8) ?? "").contains("404 Not Found"))

        let pendingRes = await server.routeRequest(raw: "GET /jobs/pending HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
        let pendingStr = String(data: pendingRes, encoding: .utf8) ?? ""
        #expect(pendingStr.contains("officekit"))
        #expect(store.pendingJobs().isEmpty)

        let postBody = #"{"ok":true,"message":"Posted on LinkedIn Company Page"}"#
        _ = await server.routeRequest(raw: "POST /jobs/\(jobId)/result HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n\(postBody)")
        #expect(store.jobs.first?.status == .completed)
        #expect(store.accounts.first(where: { $0.id == "li-officekit" })?.postsSentToday == 2)

        // Failure job + debug bundle + clear
        let failDraft = QueuedPostDraft(accountId: officeKitAcc.id, accountLabel: officeKitAcc.label, platform: .linkedin, format: .hotTake, title: "Fail", postText: "text", sourceSummary: "s")
        store.drafts.append(failDraft)
        store.enqueueBrowserPost(from: failDraft)
        let failId = store.pendingJobs()[0].id
        store.completeJob(id: failId, ok: false, message: "Timeout")
        #expect(store.jobs.first?.status == .failed)

        let telBody = #"{"level":"ERROR","source":"linkedin:OfficeKit","message":"Selector timeout","jevEvals":3}"#
        _ = await server.routeRequest(raw: "POST /telemetry HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n\(telBody)")
        #expect(store.debugLogs.contains { $0.level == .error && $0.source == "linkedin:OfficeKit" })
        #expect(store.usage.jevEvalsToday == 3)
        #expect(!store.diagnosticBundle().isEmpty)
        store.clearDebugLogs()
        #expect(store.debugLogs.isEmpty)

        // Live NWListener smoke test on ephemeral port 14789
        let liveServer = LocalBridgeServer(port: 14789, store: store)
        liveServer.start()
        try await Task.sleep(for: .milliseconds(200))
        let (liveData, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:14789/health")!)
        #expect((String(data: liveData, encoding: .utf8) ?? "").contains("\"ok\":true"))
        liveServer.stop()
    }

    @Test("Covers AppStateStore persistence, usage rollover, debug gating, and growth metrics")
    @MainActor
    func storePersistenceRolloverAndEdgeCases() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-persist-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        store.config.manualNotes = "Manual dev note"
        store.config.debugMode = false
        store.saveConfig()
        store.log(level: .debug, source: "test", message: "should be gated")
        #expect(store.debugLogs.isEmpty)

        store.config.debugMode = true
        for i in 0..<205 {
            store.log(level: .debug, source: "test", message: "msg-\(i)")
        }
        #expect(store.debugLogs.count == 200)

        store.growthMetrics.append(
            GrowthMetricEntry(date: "2026-12-07", accountId: "x-personal", followers: 100, newFollowers: 5, unfollowers: 1, impressions: 500, bookmarks: 10, format: .breakdown)
        )
        store.saveGrowthMetrics()

        // Usage day rollover
        store.usage.date = "2020-01-01"
        store.usage.anthropicUsd30d = 1.25
        store.saveUsage()
        let reloadedOldDay = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        #expect(reloadedOldDay.usage.anthropicUsdToday == 0)
        #expect(reloadedOldDay.usage.anthropicUsd30d == 1.25)

        reloadedOldDay.usage.date = "2020-01-01"
        reloadedOldDay.recordAnthropicUsage(inputTokens: 500, outputTokens: 100)
        #expect(reloadedOldDay.usage.date == AppStateStore.todayString())

        let (ctxText, src) = reloadedOldDay.composeContextString(for: nil, days: 3)
        #expect(ctxText.contains("Manual dev note"))
        #expect(src.contains("Notes"))

        reloadedOldDay.startScheduler()
        reloadedOldDay.startScheduler()

        // Reload same-day persisted state
        let reloadedSameDay = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        #expect(reloadedSameDay.growthMetrics.count == 1)
        #expect(reloadedSameDay.accounts.count >= 2)
    }
}
