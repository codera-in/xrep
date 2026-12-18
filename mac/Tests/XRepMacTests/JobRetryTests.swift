import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Failed X posts: retry, discard and stuck jobs", .serialized)
struct JobRetryTests {
    private func makeStore() -> (AppStateStore, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-retry-\(UUID().uuidString)")
        return (AppStateStore(baseDir: tmp, secrets: MemorySecretStore()), tmp)
    }

    private func job(_ text: String, status: ExtensionJobStatus = .pending, dryRun: Bool = true) -> ExtensionJob {
        ExtensionJob(accountId: "acc", accountLabel: "X · Personal", platform: .x, action: .publishPost, text: text, dryRun: dryRun, status: status)
    }

    @Test("Retry puts a failed post back in line in the current mode, clearing the old reason")
    func retry() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let failed = job("one-time purchase", dryRun: true)
        store.jobs = [failed]
        store.completeJob(id: failed.id, ok: false, message: "Content script timed out on PUBLISH_POST")
        #expect(store.jobs[0].status == .failed)
        #expect(store.jobs[0].updatedAt != nil)

        // Mode is Live (no settings file says dry_run), so the retry posts for real.
        store.retryJob(id: failed.id)
        #expect(store.jobs[0].status == .pending)
        #expect(store.jobs[0].dryRun == false)
        #expect(store.jobs[0].resultMessage == nil)
        #expect(store.pendingJobs().map(\.id) == [failed.id])
    }

    @Test("Only a published post counts toward the daily post cap; a bookmark sync does not")
    func onlyPostsCount() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let acc = SocialAccountProfile(platform: .x, kind: .personal, label: "X · Personal", targetHandleOrUrl: "me", bio: "")
        store.accounts = [acc]
        let sync = ExtensionJob(accountId: acc.id, accountLabel: acc.label, platform: .x, action: .syncBookmarks,
                                text: "", dryRun: false, status: .dispatched)
        let post = ExtensionJob(accountId: acc.id, accountLabel: acc.label, platform: .x, action: .publishPost,
                                text: "hi", dryRun: false, status: .dispatched)
        store.jobs = [sync, post]
        store.completeJob(id: sync.id, ok: true, message: "Synced 3 new X bookmark(s)")
        #expect(store.accounts[0].postsSentToday == 0)
        store.completeJob(id: post.id, ok: true, message: "posted")
        #expect(store.accounts[0].postsSentToday == 1)
    }

    @Test("Retry and Discard do nothing to jobs that did not fail")
    func onlyFailed() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let done = job("posted", status: .completed)
        let inFlight = job("posting", status: .dispatched)
        store.jobs = [done, inFlight]
        store.retryJob(id: done.id)
        store.retryJob(id: inFlight.id)
        store.discardJob(id: done.id)
        store.discardJob(id: inFlight.id)
        #expect(store.jobs.map(\.status) == [.completed, .dispatched])
    }

    @Test("Discard removes a failed post without posting it")
    func discard() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let failed = job("old post", status: .failed)
        store.jobs = [failed]
        store.discardJob(id: failed.id)
        #expect(store.jobs.isEmpty)
        #expect(store.pendingJobs().isEmpty)
    }

    @Test("A post collected but never reported on fails after 15 minutes, and is never re-sent by itself")
    func stuck() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let t0 = Date()
        let stuck = job("stuck")
        store.jobs = [stuck]
        store.markJobDispatched(id: stuck.id, now: t0)

        store.failStuckJobs(now: t0.addingTimeInterval(14 * 60))
        #expect(store.jobs[0].status == .dispatched)

        store.failStuckJobs(now: t0.addingTimeInterval(16 * 60))
        #expect(store.jobs[0].status == .failed)
        #expect(store.jobs[0].resultMessage == AppStateStore.stuckJobMessage)
        #expect(store.pendingJobs().isEmpty)
    }

    @Test("Jobs saved before updatedAt existed still load")
    func oldJobsDecode() throws {
        let old = #"{"id":"a","createdAt":0,"accountId":"acc","accountLabel":"X","platform":"x","action":"PUBLISH_POST","text":"hi","dryRun":false,"status":"failed"}"#
        let decoded = try JSONDecoder().decode(ExtensionJob.self, from: Data(old.utf8))
        #expect(decoded.updatedAt == nil)
        #expect(decoded.status == .failed)
    }
}
