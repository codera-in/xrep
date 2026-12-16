import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Daily activity history", .serialized)
struct ActivityHistoryTests {
    private func makeStore() -> (AppStateStore, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-act-\(UUID().uuidString)")
        return (AppStateStore(baseDir: tmp, secrets: MemorySecretStore()), tmp)
    }

    @Test("Reports keep the highest count per day, are saved, and a late lower report changes nothing")
    func record() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let today = AppStateStore.todayString()
        store.recordExtensionStats(["date": today, "repliesSent": 5, "followBacksSent": 2, "handshakesSent": 1, "mentionRepliesSent": 3])
        store.recordExtensionStats(["date": today, "repliesSent": 4, "followBacksSent": 6])
        #expect(store.activityToday(.replies) == 5)
        #expect(store.activityToday(.followBacks) == 6)
        #expect(store.activityToday(.handshakes) == 1)
        #expect(store.activityToday(.mentionReplies) == 3)
        let again = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        #expect(again.activityToday(.replies) == 5)
        store.recordExtensionStats(["repliesSent": 9])
        store.recordExtensionStats(["date": "bad", "repliesSent": 9])
        #expect(store.activity.count == 1)
    }

    @Test("The 10-day series is oldest first, with zero for missing days; posts come from completed jobs")
    func series() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let now = Date()
        let threeAgo = Calendar.current.date(byAdding: .day, value: -3, to: now)!
        store.recordExtensionStats(["date": AppStateStore.todayString(date: threeAgo), "repliesSent": 7])
        var job = ExtensionJob(accountId: "a", accountLabel: "X", platform: .x, action: .publishPost, text: "t", dryRun: false, status: .completed)
        job.updatedAt = now
        store.jobs.append(job)
        let replies = store.activitySeries(.replies, days: 10, now: now)
        #expect(replies.count == 10)
        #expect(replies[6].value == 7)
        #expect(replies.last?.value == 0)
        #expect(store.activityToday(.posts, now: now) == 1)
    }

    @Test("Only the last 60 days are kept")
    func trims() {
        let (store, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        for back in 0..<70 {
            let d = Calendar.current.date(byAdding: .day, value: -back, to: Date())!
            store.recordExtensionStats(["date": AppStateStore.todayString(date: d), "repliesSent": 1])
        }
        #expect(store.activity.count == 60)
        #expect(store.activity.last?.date == AppStateStore.todayString())
    }
}
