import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Daily drafts are made once a day and posted only after Approve")
struct DailyDraftsTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: hour, minute: minute))!
    }

    private func makeStore() throws -> (AppStateStore, () -> Int) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-daily-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = AppStateStore(baseDir: dir, secrets: MemorySecretStore())
        var calls = 0
        store.draftWriter = { account, format, _, _, _ in
            calls += 1
            return ("\(account.label) \(format.rawValue) \(calls)", "post \(calls)")
        }
        return (store, { calls })
    }

    @Test("nothing before 08:00; after it, one draft per post time, made once")
    func onceADay() async throws {
        let (store, calls) = try makeStore()
        #expect(store.accountsDueForDailyDrafts(now: at(7, 59), calendar: calendar).isEmpty)

        let made = await store.makeDailyDrafts(now: at(8, 5), calendar: calendar)
        // Default accounts: X personal (2 times, cap 2) and LinkedIn personal (1 time, cap 1).
        #expect(made == 3)
        #expect(calls() == 3)
        let x = store.drafts.filter { $0.platform == .x }
        #expect(x.map { $0.scheduledFor } == [at(10), at(20)])
        #expect(store.drafts.allSatisfy { $0.autoDrafted == true && $0.approved == nil })

        // A second tick the same day makes nothing.
        #expect(await store.makeDailyDrafts(now: at(9), calendar: calendar) == 0)
        #expect(store.accountsDueForDailyDrafts(now: at(23), calendar: calendar).isEmpty)
    }

    @Test("a post time already past is left for the owner to post when they approve")
    func pastTimes() async throws {
        let (store, _) = try makeStore()
        await store.makeDailyDrafts(now: at(15), calendar: calendar)
        let x = store.drafts.filter { $0.platform == .x }
        #expect(x.map { $0.scheduledFor } == [nil, at(20)])
    }

    @Test("an unapproved draft never posts; an approved one posts at its time")
    func approveThenPost() async throws {
        let (store, _) = try makeStore()
        await store.makeDailyDrafts(now: at(8), calendar: calendar)
        let evening = store.drafts.first { $0.scheduledFor == at(20) }!

        store.processDueScheduledDrafts(now: at(21))
        #expect(store.jobs.isEmpty)

        store.approveDraft(evening.id, now: at(9))
        #expect(store.jobs.isEmpty)
        store.processDueScheduledDrafts(now: at(19, 59))
        #expect(store.jobs.isEmpty)
        store.processDueScheduledDrafts(now: at(20))
        #expect(store.jobs.count == 1)
        #expect(store.jobs[0].text == evening.postText)
        #expect(!store.drafts.contains { $0.id == evening.id })
    }

    @Test("approving a draft whose time has passed sends it now; LinkedIn is never sent")
    func approveNow() async throws {
        let (store, _) = try makeStore()
        await store.makeDailyDrafts(now: at(15), calendar: calendar)
        let now = store.drafts.first { $0.platform == .x && $0.scheduledFor == nil }!
        store.approveDraft(now.id, now: at(15))
        #expect(store.jobs.count == 1)

        let li = store.drafts.first { $0.platform == .linkedin }!
        store.approveDraft(li.id, now: at(15))
        #expect(store.jobs.count == 1)
    }

    @Test("accounts with daily drafts off, or company pages by default, get none")
    func optOut() async throws {
        let (store, _) = try makeStore()
        store.accounts[1].autoDraftOn = false
        store.accounts.append(SocialAccountProfile(platform: .linkedin, kind: .companyPage, label: "Page", targetHandleOrUrl: ""))
        let made = await store.makeDailyDrafts(now: at(8), calendar: calendar)
        #expect(made == 2)
        #expect(store.drafts.allSatisfy { $0.platform == .x })
    }

    @Test("Draft more now makes a fresh set even after today's are made")
    func draftMore() async throws {
        let (store, _) = try makeStore()
        await store.makeDailyDrafts(now: at(8), calendar: calendar)
        let more = await store.makeDailyDrafts(now: at(9), force: true, calendar: calendar)
        #expect(more == 3)
        #expect(store.drafts.count == 6)
    }

    @Test("redraft replaces the text and clears an approval")
    func redraftClearsApproval() async throws {
        let (store, _) = try makeStore()
        await store.makeDailyDrafts(now: at(8), calendar: calendar)
        let d = store.drafts.first { $0.scheduledFor == at(20) }!
        store.approveDraft(d.id, now: at(9))
        await store.redraft(d.id)
        let after = store.drafts.first { $0.id == d.id }!
        #expect(after.postText != d.postText)
        #expect(after.approved == nil)
    }

    @Test("post times: invalid entries are skipped and the cap limits the count")
    func slots() {
        var acc = SocialAccountProfile(platform: .x, label: "X", targetHandleOrUrl: "", dailyPostCap: 1)
        acc.postTimes = ["20:00", "nope", "09:15"]
        let slots = AppStateStore.todaysSlots(for: acc, now: at(8), calendar: calendar)
        #expect(slots == [at(9, 15)])
    }
}
