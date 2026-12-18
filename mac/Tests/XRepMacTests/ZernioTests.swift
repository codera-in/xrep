import Foundation
import Testing
@testable import XRepMacCore

/// A pretend zernio.com: answers by "METHOD path" and records every request. Nothing leaves the machine.
final class FakeZernio: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String: (Int, Data)] = [:]
    private(set) var requests: [URLRequest] = []

    func reply(_ route: String, _ status: Int, _ json: String) {
        lock.withLock { replies[route] = (status, Data(json.utf8)) }
    }

    /// Raw bytes (an image) for a route.
    func replyData(_ route: String, _ data: Data) {
        lock.withLock { replies[route] = (200, data) }
    }

    func reply(_ route: String, _ json: String) { reply(route, 200, json) }

    var routes: [String] {
        lock.withLock { requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" } }
    }

    var transport: ZernioClient.Transport {
        { [self] req in
            lock.withLock {
                requests.append(req)
                let route = "\(req.httpMethod ?? "") \(req.url?.path ?? "")"
                guard let (status, data) = replies[route] else { return (Data(#"{"error":"no fake reply"}"#.utf8), 500) }
                return (data, status)
            }
        }
    }
}

@MainActor
@Suite("Approved X posts through Zernio", .serialized)
struct ZernioTests {
    private let accountsJSON = #"{"accounts":[{"_id":"zx1","platform":"twitter","username":"imsedhu","isActive":true}]}"#

    private func makeStore(withKey: Bool = true, linkedInKey: Bool = false) -> (AppStateStore, FakeZernio, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-zernio-\(UUID().uuidString)")
        let secrets = MemorySecretStore()
        if withKey { secrets.set(AppStateStore.zernioKeyName, "sk_test") }
        if linkedInKey { secrets.set(AppStateStore.zernioLinkedInKeyName, "sk_li") }
        let store = AppStateStore(baseDir: tmp, secrets: secrets)
        let fake = FakeZernio()
        store.zernioTransport = fake.transport
        return (store, fake, tmp)
    }

    private func xDraft(_ store: AppStateStore, text: String = "one-time purchase beats subscriptions", at: Date?) -> QueuedPostDraft {
        let acc = store.accounts.first { $0.platform == .x }!
        let draft = QueuedPostDraft(accountId: acc.id, accountLabel: acc.label, platform: .x, format: .hotTake, title: "t", postText: text, sourceSummary: "s", scheduledFor: at)
        store.drafts.append(draft)
        return draft
    }

    @Test("Approve schedules on Zernio with its time, timezone and a one-time key, and never also goes to Chrome")
    func approveSchedules() async throws {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"p1","status":"scheduled","platforms":[{"platform":"twitter","status":"pending"}]}}"#)
        let now = Date()
        let at = now.addingTimeInterval(3600)
        let draft = xDraft(store, at: at)

        await store.approve(draft.id, now: now)

        #expect(store.drafts[0].zernioPostId == "p1")
        #expect(store.drafts[0].approved == true)
        #expect(store.jobs.first?.status == .scheduled)
        #expect(store.jobs.first?.zernioPostId == "p1")
        #expect(store.pendingJobs().isEmpty)

        let post = try #require(fake.requests.first { $0.httpMethod == "POST" })
        #expect(post.value(forHTTPHeaderField: "Authorization") == "Bearer sk_test")
        #expect(post.value(forHTTPHeaderField: "Idempotency-Key") == AppStateStore.scheduleKey(draftId: draft.id, text: draft.postText, at: draft.scheduledFor))
        let body = try #require(JSONSerialization.jsonObject(with: post.httpBody ?? Data()) as? [String: Any])
        #expect(body["scheduledFor"] as? String == ZernioClient.wallClock(at, in: .current))
        #expect(body["timezone"] as? String == TimeZone.current.identifier)
        #expect((body["platforms"] as? [[String: Any]])?.first?["accountId"] as? String == "zx1")

        // At its time, the Chrome path skips it: Zernio publishes it.
        store.processDueScheduledDrafts(now: at.addingTimeInterval(60))
        #expect(store.jobs.count == 1)
        #expect(store.pendingJobs().isEmpty)
    }

    @Test("A published post shows its link, leaves the drafts and counts toward today's posts")
    func publishedPost() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"p1","status":"scheduled"}}"#)
        let now = Date()
        let draft = xDraft(store, at: now.addingTimeInterval(120))
        await store.approve(draft.id, now: now)
        let before = store.accounts.first { $0.id == draft.accountId }!.postsSentToday

        // Not due yet: Zernio is not asked.
        await store.checkZernioPosts(now: now.addingTimeInterval(60), force: true)
        #expect(!fake.routes.contains("GET /api/v1/posts/p1"))

        fake.reply("GET /api/v1/posts/p1", #"{"post":{"_id":"p1","status":"published","platforms":[{"platform":"twitter","status":"published","platformPostUrl":"https://x.com/imsedhu/status/1"}]}}"#)
        await store.checkZernioPosts(now: now.addingTimeInterval(180), force: true)
        #expect(store.jobs[0].status == .completed)
        #expect(store.jobs[0].postUrl == "https://x.com/imsedhu/status/1")
        #expect(store.drafts.isEmpty)
        #expect(store.accounts.first { $0.id == draft.accountId }!.postsSentToday == before + 1)
    }

    @Test("X pushing back through Zernio fails the post with Zernio's reason and pauses XRep")
    func failedPostPauses() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"p1","status":"scheduled"}}"#)
        fake.reply("GET /api/v1/posts/p1", #"{"post":{"_id":"p1","status":"failed","platforms":[{"platform":"twitter","status":"failed","errorMessage":"Too many requests","errorCategory":"user_abuse"}]}}"#)
        let now = Date()
        let draft = xDraft(store, at: nil)
        await store.approve(draft.id, now: now)
        await store.checkZernioPosts(now: now.addingTimeInterval(5), force: true)
        #expect(store.jobs[0].status == .failed)
        #expect(store.jobs[0].resultMessage == "Zernio: Too many requests")
        #expect(store.safety.strikes == 1)
        #expect(store.cooldownRefusal() != nil)
    }

    @Test("Retry uses Zernio's retry of the same post; Discard deletes it in Zernio")
    func retryAndDiscard() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"p1","status":"scheduled"}}"#)
        fake.reply("GET /api/v1/posts/p1", #"{"post":{"_id":"p1","status":"failed","platforms":[{"platform":"twitter","errorMessage":"duplicate content"}]}}"#)
        fake.reply("POST /api/v1/posts/p1/retry", #"{"post":{"_id":"p1","status":"publishing"}}"#)
        fake.reply("DELETE /api/v1/posts/p1", #"{}"#)
        let now = Date()
        let draft = xDraft(store, at: nil)
        await store.approve(draft.id, now: now)
        await store.checkZernioPosts(now: now, force: true)
        #expect(store.jobs[0].status == .failed)

        await store.retry(store.jobs[0].id, now: now)
        #expect(store.jobs[0].status == .scheduled)
        #expect(fake.routes.filter { $0 == "POST /api/v1/posts" }.count == 1)  // no second post created

        await store.checkZernioPosts(now: now, force: true)
        await store.discard(store.jobs[0].id)
        #expect(fake.routes.contains("DELETE /api/v1/posts/p1"))
        #expect(store.jobs.isEmpty)
    }

    @Test("Undo Approve cancels the post in Zernio and the draft waits again")
    func undo() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"p1","status":"scheduled"}}"#)
        fake.reply("DELETE /api/v1/posts/p1", 404, #"{"error":"not found"}"#)  // already gone counts as cancelled
        let draft = xDraft(store, at: Date().addingTimeInterval(3600))
        await store.approve(draft.id)
        await store.undoApprove(draft.id)
        #expect(store.drafts[0].approved == nil)
        #expect(store.drafts[0].zernioPostId == nil)
        #expect(store.jobs.isEmpty)
    }

    @Test("Without a key, or while paused, nothing is sent to Zernio")
    func noKeyOrPaused() async {
        let (store, fake, tmp) = makeStore(withKey: false)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let draft = xDraft(store, at: nil)
        await store.approve(draft.id)
        #expect(fake.requests.isEmpty)
        #expect(store.jobs.first?.status == .pending)  // the Chrome path, as before

        let (paused, fake2, tmp2) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp2) }
        paused.safety = SafetyState(strikes: 1, lastStrikeAt: Date(), cooldownUntil: Date().addingTimeInterval(3600))
        let d2 = xDraft(paused, at: nil)
        await paused.approve(d2.id)
        #expect(fake2.requests.isEmpty)
        #expect(paused.drafts[0].approved == nil)
    }

    private let bothJSON = #"{"accounts":[{"_id":"zx1","platform":"twitter","username":"imsedhu","isActive":true},{"_id":"zl1","platform":"linkedin","displayName":"Sedhuraja Nallayan","isActive":true}]}"#

    @Test("A personal LinkedIn draft is scheduled on Zernio's LinkedIn account")
    func linkedInPersonal() async throws {
        let (store, fake, tmp) = makeStore(linkedInKey: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", bothJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pl","status":"scheduled","platforms":[{"platform":"linkedin","status":"pending"}]}}"#)
        let acc = try #require(store.accounts.first { $0.platform == .linkedin && $0.kind == .personal })
        let draft = QueuedPostDraft(accountId: acc.id, accountLabel: acc.label, platform: .linkedin, format: .hotTake, title: "t", postText: "why i stopped charging monthly", sourceSummary: "s", scheduledFor: nil)
        store.drafts.append(draft)
        #expect(store.postsViaZernio(draft))

        await store.approve(draft.id)

        #expect(store.drafts[0].zernioPostId == "pl")
        #expect(store.jobs.first?.platform == .linkedin)
        let post = try #require(fake.requests.first { $0.httpMethod == "POST" })
        let body = try #require(JSONSerialization.jsonObject(with: post.httpBody ?? Data()) as? [String: Any])
        let target = (body["platforms"] as? [[String: Any]])?.first
        #expect(target?["platform"] as? String == "linkedin")
        #expect(target?["accountId"] as? String == "zl1")
        // LinkedIn uses the second Zernio account's key, never the X key.
        #expect(post.value(forHTTPHeaderField: "Authorization") == "Bearer sk_li")
        #expect(await store.testZernio(.linkedin) == "Connected · LinkedIn Sedhuraja Nallayan")
        #expect(await store.testZernio(.x) == "Connected · X @imsedhu")
    }

    @Test("Without the LinkedIn key, LinkedIn drafts stay Copy & Open even when the X key is saved")
    func linkedInNeedsItsOwnKey() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let acc = store.accounts.first { $0.platform == .linkedin && $0.kind == .personal }!
        let draft = QueuedPostDraft(accountId: acc.id, accountLabel: acc.label, platform: .linkedin, format: .hotTake, title: "t", postText: "p", sourceSummary: "s", scheduledFor: nil)
        store.drafts.append(draft)
        #expect(!store.postsViaZernio(draft))
        await store.approve(draft.id)
        #expect(fake.requests.isEmpty)
        #expect(await store.testZernio(.linkedin) == "No LinkedIn Zernio key saved. Save a key first.")
    }

    @Test("A company page draft stays Copy & Open: Approve sends nothing")
    func companyPageStaysManual() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let page = SocialAccountProfile(platform: .linkedin, kind: .companyPage, label: "LinkedIn · Company page", targetHandleOrUrl: "https://www.linkedin.com/company/x/")
        store.accounts.append(page)
        let draft = QueuedPostDraft(accountId: page.id, accountLabel: page.label, platform: .linkedin, format: .hotTake, title: "t", postText: "shipped", sourceSummary: "s", scheduledFor: nil)
        store.drafts.append(draft)
        #expect(!store.postsViaZernio(draft))
        await store.approve(draft.id)
        #expect(fake.requests.isEmpty)
        #expect(store.drafts[0].approved == nil)
    }

    @Test("X posts waiting for Chrome move to Zernio once a key is saved, and Chrome can no longer take them")
    func movesChromeJobs() async throws {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pm","status":"scheduled"}}"#)
        let acc = store.accounts.first { $0.platform == .x }!
        let job = ExtensionJob(accountId: acc.id, accountLabel: acc.label, platform: .x, action: .publishPost, text: "built officekit as one app", dryRun: false, status: .pending)
        store.jobs = [job]

        await store.moveChromeJobsToZernio()

        #expect(store.pendingJobs().isEmpty)
        #expect(store.jobs[0].status == .scheduled)
        #expect(store.jobs[0].zernioPostId == "pm")
        let post = try #require(fake.requests.first { $0.httpMethod == "POST" })
        #expect(post.value(forHTTPHeaderField: "Idempotency-Key") == job.id)
    }

    @Test("A post that cannot move to Zernio fails with the reason instead of going to Chrome")
    func moveFailureFails() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 400, #"{"error":"duplicate content"}"#)
        let acc = store.accounts.first { $0.platform == .x }!
        store.jobs = [ExtensionJob(accountId: acc.id, accountLabel: acc.label, platform: .x, action: .publishPost, text: "x", dryRun: false, status: .pending)]
        await store.moveChromeJobsToZernio()
        #expect(store.jobs[0].status == .failed)
        #expect(store.jobs[0].resultMessage?.contains("duplicate content") == true)
        #expect(store.pendingJobs().isEmpty)
    }

    private func companyPage(_ store: AppStateStore, linked: String?) -> SocialAccountProfile {
        var page = SocialAccountProfile(platform: .linkedin, kind: .companyPage, label: "LinkedIn EasyDP", targetHandleOrUrl: "https://www.linkedin.com/company/easydp/admin/")
        page.zernioAccountId = linked
        store.accounts.append(page)
        return page
    }

    @Test("A company page linked to its Zernio account schedules as that account, at its time")
    func linkedCompanyPage() async throws {
        let (store, fake, tmp) = makeStore(linkedInKey: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pe","status":"scheduled"}}"#)
        let page = companyPage(store, linked: "zl-easydp")
        let at = Date().addingTimeInterval(86_400 * 3)
        let draft = QueuedPostDraft(accountId: page.id, accountLabel: "LinkedIn Page · New", platform: .linkedin, format: .question, title: "t", postText: "which customers said yes?", sourceSummary: "s", scheduledFor: at)
        store.drafts.append(draft)
        #expect(store.zernioBlocker(draft) == nil)
        #expect(store.currentLabel(draft) == "LinkedIn EasyDP")

        await store.approve(draft.id)

        let post = try #require(fake.requests.first { $0.httpMethod == "POST" })
        let body = try #require(JSONSerialization.jsonObject(with: post.httpBody ?? Data()) as? [String: Any])
        #expect((body["platforms"] as? [[String: Any]])?.first?["accountId"] as? String == "zl-easydp")
        #expect(body["scheduledFor"] as? String == ZernioClient.wallClock(at, in: .current))
        #expect(store.jobs.first?.accountLabel == "LinkedIn EasyDP")
    }

    @Test("Company pages the LinkedIn member manages are listed, and posting as one sends its organization URN")
    func companyPageViaOrganization() async throws {
        let (store, fake, tmp) = makeStore(linkedInKey: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", bothJSON)
        fake.reply("GET /api/v1/accounts/zl1/linkedin-organizations", #"{"organizations":[{"id":"111","name":"EasyDP","localizedName":"EasyDP"}]}"#)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"po","status":"scheduled"}}"#)

        let options = try await store.zernioAccounts(.linkedin)
        #expect(options.map(\.name) == ["Sedhuraja Nallayan", "EasyDP (page, via Sedhuraja Nallayan)"])
        #expect(await store.testZernio(.linkedin) == "Connected · LinkedIn Sedhuraja Nallayan · EasyDP (page, via Sedhuraja Nallayan)")

        var page = companyPage(store, linked: options[1].accountId)
        page.zernioOrganizationUrn = options[1].organizationUrn
        store.accounts[store.accounts.count - 1] = page
        let draft = QueuedPostDraft(accountId: page.id, platform: .linkedin, format: .question, title: "t", postText: "p", sourceSummary: "s")
        store.drafts.append(draft)
        await store.approve(draft.id)

        let post = try #require(fake.requests.first { $0.httpMethod == "POST" })
        let body = try #require(JSONSerialization.jsonObject(with: post.httpBody ?? Data()) as? [String: Any])
        let target = try #require((body["platforms"] as? [[String: Any]])?.first)
        #expect(target["accountId"] as? String == "zl1")
        #expect((target["platformSpecificData"] as? [String: Any])?["organizationUrn"] as? String == "urn:li:organization:111")
    }

    @Test("An unlinked company page says why it cannot be scheduled")
    func unlinkedCompanyPageBlocker() {
        let (store, _, tmp) = makeStore(linkedInKey: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let page = companyPage(store, linked: nil)
        let draft = QueuedPostDraft(accountId: page.id, accountLabel: page.label, platform: .linkedin, format: .question, title: "t", postText: "p", sourceSummary: "s")
        #expect(store.zernioBlocker(draft)?.contains("not linked to Zernio") == true)
    }

    @Test("Plan slots use the account's times, start after now and skip times already taken")
    func planSlots() {
        let (store, _, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let page = companyPage(store, linked: "z")
        let cal = Calendar.current
        let from = cal.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let tomorrow930 = cal.date(byAdding: .day, value: 1, to: cal.date(bySettingHour: 9, minute: 30, second: 0, of: from)!)!
        // Tomorrow 09:30 is taken by an existing draft.
        store.drafts.append(QueuedPostDraft(accountId: page.id, platform: .linkedin, format: .question, title: "t", postText: "p", sourceSummary: "s", scheduledFor: tomorrow930))

        let slots = store.planSlots(accountId: page.id, count: 3, times: ["09:30", "18:00"], from: from)
        #expect(slots.count == 3)
        #expect(slots[0] == cal.date(bySettingHour: 18, minute: 0, second: 0, of: from))
        #expect(!slots.contains(tomorrow930))
        #expect(slots == slots.sorted())
        #expect(Set(slots).count == 3)
        #expect(store.nextFreeSlot(accountId: page.id, after: from, times: ["09:30", "18:00"]) == slots[0])
        // 10 days × 1 a day = 10 different days.
        let ten = store.planSlots(accountId: page.id, count: 10, times: ["09:30"], from: from)
        #expect(Set(ten.map { cal.startOfDay(for: $0) }).count == 10)
    }

    @Test("Best slot: highest engagement in the next week, trusted cells only, free times only, Monday = 0 in UTC")
    func bestSlot() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        // Thu 17 Dec 2026, 12:00 UTC.
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12)))
        let slots = [
            BestTimeSlot(dayOfWeek: 0, hour: 4, avgEngagement: 40, postCount: 5),   // Mon 04:00 UTC
            BestTimeSlot(dayOfWeek: 4, hour: 4, avgEngagement: 90, postCount: 1),   // Fri: one post, not trusted
            BestTimeSlot(dayOfWeek: 1, hour: 10, avgEngagement: 25, postCount: 3),  // Tue
        ]
        let best = try #require(AppStateStore.bestSlot(slots, after: now, taken: []))
        #expect(best.at == utc.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 4)))  // Monday
        #expect(utc.component(.weekday, from: best.at) == 2)
        // Monday taken: the next best, Tuesday.
        let taken: Set<Int> = [Int(best.at.timeIntervalSince1970 / 60)]
        #expect(AppStateStore.bestSlot(slots, after: now, taken: taken)?.slot.dayOfWeek == 1)
        // Nothing trusted: nil, so the caller uses the post times.
        #expect(AppStateStore.bestSlot([slots[1]], after: now, taken: []) == nil)
        #expect(ZernioClient.parseBestTimes(["slots": [["day_of_week": 2, "hour": 9, "avg_engagement": 12.5, "post_count": 4], ["hour": 3]]])
                == [BestTimeSlot(dayOfWeek: 2, hour: 9, avgEngagement: 12.5, postCount: 4)])
    }

    @Test("Pick a time asks Zernio for a LinkedIn draft, falls back to the post times, and says which")
    func pickTime() async throws {
        let (store, fake, tmp) = makeStore(linkedInKey: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let page = companyPage(store, linked: "z-page")
        let draft = QueuedPostDraft(accountId: page.id, platform: .linkedin, format: .question, title: "t", postText: "p", sourceSummary: "s")
        store.drafts.append(draft)

        fake.reply("GET /api/v1/analytics/best-time", #"{"slots":[{"day_of_week":2,"hour":4,"avg_engagement":31.6,"post_count":6}]}"#)
        await store.pickTime(draft.id)
        let req = try #require(fake.requests.first { $0.url?.path == "/api/v1/analytics/best-time" })
        #expect(req.url?.query?.contains("accountId=z-page") == true)
        #expect(req.url?.query?.contains("platform=linkedin") == true)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let at = try #require(store.drafts[0].scheduledFor)
        #expect(utc.component(.weekday, from: at) == 4 && utc.component(.hour, from: at) == 4)  // Wednesday 04:00 UTC
        #expect(store.pickTimeNotes[draft.id] == "Zernio best time: avg 32 engagement over 6 posts")

        // Asked again within the hour: the cached answer, no second call.
        let calls = fake.requests.count
        await store.pickTime(draft.id)
        #expect(fake.requests.count == calls)

        // No data: the account's post time, and the card says why.
        store.bestTimeCache = [:]
        fake.reply("GET /api/v1/analytics/best-time", #"{"slots":[]}"#)
        await store.pickTime(draft.id)
        #expect(store.pickTimeNotes[draft.id] == "Your post time · Zernio has too little engagement data yet")
        let fallback = try #require(store.drafts[0].scheduledFor)
        #expect(Calendar.current.component(.minute, from: fallback) == 30)  // 09:30 default

        // X: never asks Zernio's analytics.
        let x = QueuedPostDraft(accountId: "x-acc", platform: .x, format: .question, title: "t", postText: "p", sourceSummary: "s")
        store.drafts.append(x)
        let before = fake.requests.count
        await store.pickTime(x.id)
        #expect(fake.requests.count == before)
        #expect(store.drafts[1].scheduledFor != nil)
    }

    @Test("Schedule all sends every timed, schedulable draft and skips the rest")
    func scheduleAllDrafts() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pa","status":"scheduled"}}"#)
        let later = Date().addingTimeInterval(7200)
        _ = xDraft(store, text: "a", at: later)
        _ = xDraft(store, text: "b", at: later.addingTimeInterval(3600))
        _ = xDraft(store, text: "no time", at: nil)
        let done = await store.scheduleAll()
        #expect(done == 2)
        #expect(store.drafts.filter { $0.zernioPostId != nil }.count == 2)
        #expect(store.drafts.first { $0.postText == "no time" }?.approved == nil)
    }

    @Test("A plan asks each new post for a different angle")
    func planAvoidsRepeats() {
        #expect(ClaudeService.avoidLine([]) == nil)
        let line = ClaudeService.avoidLine(["Who said yes?", " "]) ?? ""
        #expect(line.contains("different angle"))
        #expect(line.contains("- Who said yes?"))
    }

    @Test("Cost labels and the wall-clock time")
    func helpers() {
        #expect(ZernioClient.costLabel(for: "shipping today") == "$0.015")
        #expect(ZernioClient.costLabel(for: "try officekit.app") == "$0.20 · has a link")
        #expect(ZernioClient.hasLink("see https://example.com/x"))
        #expect(!ZernioClient.hasLink("one-time purchase. no cloud."))
        let ist = TimeZone(identifier: "Asia/Kolkata")!
        #expect(ZernioClient.wallClock(Date(timeIntervalSince1970: 0), in: ist) == "1970-01-01T05:30:00")
    }

    @Test("Review tabs: a scheduled post moves from To review to Scheduled (one row), then to Sent")
    func reviewTabs() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"p1","status":"scheduled"}}"#)
        let now = Date()
        let draft = xDraft(store, at: now.addingTimeInterval(3600))
        _ = xDraft(store, text: "second draft", at: nil)
        #expect(store.count(.toReview) == 2)

        await store.approve(draft.id, now: now)
        #expect(store.count(.toReview) == 1)
        #expect(store.scheduledRows.count == 1)                 // the draft and its job are one row
        #expect(store.scheduledRows.first?.draftId == draft.id) // so Undo works from the Scheduled tab
        #expect(store.count(.sent) == 0)
        #expect(store.scheduling.isEmpty)
        #expect(store.scheduleErrors.isEmpty)

        if let i = store.jobs.firstIndex(where: { $0.zernioPostId == "p1" }) { store.jobs[i].status = .completed }
        #expect(store.count(.scheduled) == 0)
        #expect(store.count(.sent) == 1)
    }

    @Test("Zernio refusing shows its reason on the card, and the spinner state clears")
    func scheduleError() async {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 400, #"{"error":"token expired"}"#)
        let draft = xDraft(store, at: Date().addingTimeInterval(3600))

        await store.approve(draft.id)
        #expect(store.scheduling.isEmpty)
        #expect(store.scheduleErrors[draft.id]?.hasPrefix("Zernio:") == true)
        #expect(store.count(.toReview) == 1)
        #expect(store.count(.scheduled) == 0)
    }
}
