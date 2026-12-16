import Foundation
import Testing
@testable import XRepMacCore

private let hour: TimeInterval = 3600
private let day: TimeInterval = 24 * hour
private let t0 = Date(timeIntervalSince1970: 1_796_803_200) // 2026-12-09T12:00:00Z

@Suite("Account safety policy")
struct SafetyPolicyTests {
    @Test("first warning pauses for 48 hours")
    func firstStrike() {
        let s = SafetyPolicy.registerStrike(SafetyState(), now: t0)
        #expect(s.strikes == 1)
        #expect(s.cooldownUntil == t0.addingTimeInterval(48 * hour))
        #expect(s.lastStrikeAt == t0)
    }

    @Test("each repeat doubles the pause and it caps at 14 days")
    func escalationAndCap() {
        var s = SafetyPolicy.registerStrike(SafetyState(), now: t0)
        s = SafetyPolicy.registerStrike(s, now: t0.addingTimeInterval(3 * day))
        #expect(s.strikes == 2)
        #expect(s.cooldownUntil == t0.addingTimeInterval(3 * day + 96 * hour))
        s = SafetyPolicy.registerStrike(s, now: t0.addingTimeInterval(8 * day))
        #expect(s.cooldownUntil == t0.addingTimeInterval(8 * day + 192 * hour))
        s = SafetyPolicy.registerStrike(s, now: t0.addingTimeInterval(20 * day))
        s = SafetyPolicy.registerStrike(s, now: t0.addingTimeInterval(40 * day))
        #expect(s.cooldownUntil == t0.addingTimeInterval(40 * day + 336 * hour))
        #expect(SafetyPolicy.nextPauseHours(strikes: 9) == 336)
    }

    @Test("one strike is forgiven per 14 clean days, counted from the end of the pause")
    func decay() {
        let pauseEnd = t0.addingTimeInterval(day)
        let s = SafetyState(strikes: 3, lastStrikeAt: t0, cooldownUntil: pauseEnd)
        // 14 days after the strike is only 13 clean days after the pause ends.
        #expect(SafetyPolicy.decay(s, now: t0.addingTimeInterval(14 * day)).strikes == 3)
        let once = SafetyPolicy.decay(s, now: pauseEnd.addingTimeInterval(14 * day))
        #expect(once.strikes == 2)
        #expect(once.lastStrikeAt == pauseEnd.addingTimeInterval(14 * day))
        // Part-way through the next period, the unused clean days are kept.
        let partial = SafetyPolicy.decay(s, now: pauseEnd.addingTimeInterval(20 * day))
        #expect(partial.strikes == 2)
        #expect(partial.lastStrikeAt == pauseEnd.addingTimeInterval(14 * day))
        #expect(SafetyPolicy.decay(s, now: t0.addingTimeInterval(100 * day)).strikes == 0)
    }

    @Test("a warning during an active pause is the same incident and does not escalate")
    func noEscalationDuringPause() {
        let first = SafetyPolicy.recordWarning(SafetyState(), now: t0)
        let during = SafetyPolicy.recordWarning(first, now: t0.addingTimeInterval(hour))
        #expect(during == first)
        let after = SafetyPolicy.recordWarning(first, now: t0.addingTimeInterval(49 * hour))
        #expect(after.strikes == 2)
    }

    @Test("cooldown is active strictly before cooldownUntil")
    func cooldownBoundary() {
        let s = SafetyPolicy.registerStrike(SafetyState(), now: t0)
        #expect(SafetyPolicy.isCoolingDown(s, now: t0.addingTimeInterval(hour)))
        #expect(!SafetyPolicy.isCoolingDown(s, now: s.cooldownUntil!))
        #expect(!SafetyPolicy.isCoolingDown(SafetyState(), now: t0))
    }
}

@MainActor
@Suite("Account safety in the controller", .serialized)
struct SafetyStoreTests {
    private func makeStore() -> AppStateStore {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
    }

    private func enqueueJob(_ store: AppStateStore) -> String {
        let job = ExtensionJob(
            accountId: "acc",
            accountLabel: "Test",
            platform: .x,
            action: .publishPost,
            text: "hello",
            dryRun: true
        )
        store.jobs.insert(job, at: 0)
        return job.id
    }

    @Test("a rate limit reported by the worker is a strike and stops dispatch")
    func rateLimitPausesDispatch() {
        let store = makeStore()
        let id = enqueueJob(store)
        #expect(store.pendingJobs(now: t0).count == 1)
        store.completeJob(id: id, ok: false, message: "Rate limit hit", reason: "rate_limited", now: t0)
        #expect(store.safety.strikes == 1)
        #expect(store.pendingJobs(now: t0.addingTimeInterval(hour)).isEmpty)
        #expect(store.cooldownRefusal(now: t0.addingTimeInterval(hour))?.contains("strike 1") == true)
    }

    @Test("a strike raises a notification with the pause message")
    func strikeNotifies() {
        let store = makeStore()
        var seen: [String] = []
        store.notifyWarning = { _, body in seen.append(body) }
        let id = enqueueJob(store)
        store.completeJob(id: id, ok: false, message: "Rate limit hit", reason: "rate_limited", now: t0)
        #expect(seen.count == 1)
        #expect(seen.first?.contains("strike 1") == true)
    }

    @Test("a challenge is a strike")
    func challengeCounts() {
        let store = makeStore()
        let id = enqueueJob(store)
        store.completeJob(id: id, ok: false, message: "CAPTCHA", reason: "challenge", now: t0)
        #expect(store.safety.strikes == 1)
    }

    @Test("logged out pauses nothing and is not a strike")
    func loggedOutNotAStrike() {
        let store = makeStore()
        let id = enqueueJob(store)
        store.completeJob(id: id, ok: false, message: "Logged out", reason: "logged_out", now: t0)
        #expect(store.safety == SafetyState())
        #expect(store.cooldownRefusal(now: t0) == nil)
    }

    @Test("dispatch resumes once the cooldown has passed")
    func resumesAfterCooldown() {
        let store = makeStore()
        let id = enqueueJob(store)
        store.completeJob(id: id, ok: false, message: "Rate limit hit", reason: "rate_limited", now: t0)
        _ = enqueueJob(store)
        let later = t0.addingTimeInterval(49 * hour)
        #expect(store.pendingJobs(now: later).count == 1)
    }
}
