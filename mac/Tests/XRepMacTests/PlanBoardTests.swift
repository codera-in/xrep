import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Write plan board", .serialized)
struct PlanBoardTests {
    private func makeStore() -> (AppStateStore, FakeZernio, URL, SocialAccountProfile) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-plan-\(UUID().uuidString)")
        let secrets = MemorySecretStore()
        secrets.set(AppStateStore.zernioLinkedInKeyName, "sk_li")
        let store = AppStateStore(baseDir: tmp, secrets: secrets)
        let fake = FakeZernio()
        store.zernioTransport = fake.transport
        var page = SocialAccountProfile(platform: .linkedin, kind: .companyPage, label: "LinkedIn EasyDP", targetHandleOrUrl: "u", bio: "EasyDP is DPDP compliance software.")
        page.zernioAccountId = "zl-easydp"
        page.postTimes = ["09:30"]
        store.accounts.append(page)
        store.angleWriter = { _, plan, count, avoid, _ in
            (0..<count).map { (angle: "angle \($0 + 1) on \(plan.topic)\(avoid.isEmpty ? "" : " (fresh)")", style: PostFormat.question) }
        }
        store.planPostWriter = { _, style, idea, _, _ in (title: "t", postText: "\(style.rawValue): \(idea)") }
        return (store, fake, tmp, page)
    }

    @Test("Angles → drafts → scheduled: one dated row per day, each moving through the stages in place")
    func fullFlow() async throws {
        let (store, fake, tmp, page) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pp","status":"scheduled"}}"#)
        store.plan.topic = "DPDP"
        store.plan.accountIds = [page.id]
        store.plan.days = 7
        #expect(store.planStage() == .plan)

        await store.suggestAngles()
        #expect(store.plan.rows.count == 7)
        #expect(Set(store.plan.rows.compactMap(\.date).map { Calendar.current.startOfDay(for: $0) }).count == 7)
        #expect(store.planStage() == .angles)

        await store.redoAngle(store.plan.rows[0].id)
        #expect(store.plan.rows[0].angle.hasSuffix("(fresh)"))

        await store.writePlanDrafts()
        #expect(store.planStage() == .schedule)
        let first = try #require(store.drafts.first { $0.id == store.plan.rows[0].draftId })
        #expect(first.scheduledFor == store.plan.rows[0].date)
        #expect(first.postText.contains("This post's angle:"))
        #expect(first.sourceSummary == "Plan")

        await store.schedulePlan()
        #expect(store.planStage() == .done)
        #expect(store.plan.rows.allSatisfy { store.rowStatus($0) == .scheduled })
        #expect(fake.requests.filter { $0.httpMethod == "POST" }.count == 7)
    }

    @Test("A single post gets a real time; a scheduled card moves on Zernio, unschedules, and keeps its text")
    func timesAndUnschedule() async throws {
        let (store, fake, tmp, page) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pp","status":"scheduled"}}"#)
        fake.reply("PUT /api/v1/posts/pp", #"{"post":{"_id":"pp","status":"scheduled"}}"#)
        fake.reply("DELETE /api/v1/posts/pp", #"{}"#)
        store.plan.topic = "DPDP"
        store.plan.accountIds = [page.id]
        store.plan.days = 1
        await store.suggestAngles()
        let row = try #require(store.plan.rows.first)
        #expect(row.date != nil)

        let earlier = Date().addingTimeInterval(3 * 3600)
        await store.setRowTime(row.id, earlier)
        #expect(store.rowDate(store.plan.rows[0]) == earlier)
        await store.writePlanDrafts()
        #expect(store.rowDate(store.plan.rows[0]) == earlier)

        await store.schedulePlan()
        #expect(store.rowStatus(store.plan.rows[0]) == .scheduled)
        #expect(store.plan.rows[0].scheduledText?.contains("This post's angle:") == true)

        let later = earlier.addingTimeInterval(86_400)
        await store.setRowTime(row.id, later)
        let put = try #require(fake.requests.first { $0.httpMethod == "PUT" })
        let body = try #require(JSONSerialization.jsonObject(with: put.httpBody ?? Data()) as? [String: Any])
        #expect(body["scheduledFor"] as? String == ZernioClient.wallClock(later, in: .current))
        #expect(store.rowDate(store.plan.rows[0]) == later)

        fake.reply("PUT /api/v1/posts/pp", 400, #"{"error":"already published"}"#)
        await store.setRowTime(row.id, later.addingTimeInterval(3600))
        #expect(store.rowDate(store.plan.rows[0]) == later)

        await store.unscheduleRow(row.id)
        #expect(store.rowStatus(store.plan.rows[0]) == .draft)
        #expect(fake.routes.contains("DELETE /api/v1/posts/pp"))
    }

    @Test("Rewrite replaces one card's draft and keeps its time and the other cards")
    func rewrite() async throws {
        let (store, _, tmp, page) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.plan.topic = "DPDP"
        store.plan.accountIds = [page.id]
        store.plan.days = 7
        await store.suggestAngles()
        await store.writePlanDrafts()
        let first = store.plan.rows[0]
        let oldDraft = try #require(first.draftId)
        let when = store.rowDate(first)
        store.planPostWriter = { _, _, _, _, _ in (title: "t", postText: "fresh text") }
        await store.rewriteRow(first.id)
        #expect(store.plan.rows.count == 7)
        #expect(store.plan.rows[0].draftId != oldDraft)
        #expect(!store.drafts.contains { $0.id == oldDraft })
        #expect(store.rowText(store.plan.rows[0]) == "fresh text")
        #expect(store.rowDate(store.plan.rows[0]) == when)
    }

    @Test("Schedule key: same draft, text and time repeat; an edit or a new time is a new post")
    func scheduleKey() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let k = AppStateStore.scheduleKey(draftId: "d", text: "a", at: t)
        #expect(k == AppStateStore.scheduleKey(draftId: "d", text: "a", at: t))
        #expect(k != AppStateStore.scheduleKey(draftId: "d", text: "b", at: t))
        #expect(k != AppStateStore.scheduleKey(draftId: "d", text: "a", at: t.addingTimeInterval(60)))
        #expect(k.hasPrefix("d-"))
    }

    @Test("The plan is saved and loads again")
    func persists() async {
        let (store, _, tmp, page) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.plan.topic = "DPDP"
        store.plan.accountIds = [page.id]
        store.plan.days = 1
        await store.suggestAngles()
        let again = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        #expect(again.plan.rows.count == 1)
        #expect(again.plan.topic == "DPDP")
    }

    @Test("Angles parse from Claude's JSON; a fixed style wins; unknown styles fall back")
    func parseAngles() {
        let raw = #"Here: [{"angle":"Who has your number?","style":"question"},{"angle":"Lists win","style":"bogus"},{"angle":"  "}]"#
        let mixed = ClaudeService.parseAngles(raw, fixedStyle: nil)
        #expect(mixed.map(\.angle) == ["Who has your number?", "Lists win"])
        #expect(mixed.map(\.style) == [.question, .question])
        #expect(ClaudeService.parseAngles(raw, fixedStyle: .tutorial).allSatisfy { $0.style == .tutorial })
        #expect(ClaudeService.parseAngles("no json", fixedStyle: nil).isEmpty)
    }
}

@MainActor
@Suite("Warnings when a paid service fails", .serialized)
struct ServiceHealthTests {
    @Test("Key, balance, rate-limit and network failures are named; ordinary failures are not")
    func classify() {
        #expect(ServiceHealth.classify(status: 400, message: #"{"error":{"message":"Your credit balance is too low to access the Anthropic API."}}"#) == "Out of credit or balance")
        #expect(ServiceHealth.classify(status: 402, message: "x") == "Out of credit or balance")
        #expect(ServiceHealth.classify(status: 400, message: #"{"type":"error","error":{"type":"invalid_request_error","message":"You have reached your specified API usage limits."}}"#) == "Out of credit or balance")
        #expect(ServiceHealth.classify(status: 401, message: "invalid x-api-key") == "Key not accepted")
        #expect(ServiceHealth.classify(status: 429, message: "slow down") == "Rate limited or busy")
        #expect(ServiceHealth.classify(status: nil, message: "The Internet connection appears to be offline.") == "Not reachable")
        #expect(ServiceHealth.classify(status: 400, message: "duplicate content") == nil)
    }

    @Test("A failing Zernio key shows a warning under its name, and the next success clears it")
    func zernioWarningClears() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-health-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let secrets = MemorySecretStore()
        secrets.set(AppStateStore.zernioKeyName, "sk_bad")
        let store = AppStateStore(baseDir: tmp, secrets: secrets)
        let fake = FakeZernio()
        store.zernioTransport = fake.transport

        fake.reply("GET /api/v1/accounts", 401, #"{"error":"Invalid API key"}"#)
        _ = await store.testZernio(.x)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.serviceIssues["Zernio X"]?.problem == "Key not accepted")

        fake.reply("GET /api/v1/accounts", #"{"accounts":[{"_id":"zx1","platform":"twitter","username":"imsedhu","isActive":true}]}"#)
        _ = await store.testZernio(.x)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.serviceIssues["Zernio X"] == nil)
    }
}
