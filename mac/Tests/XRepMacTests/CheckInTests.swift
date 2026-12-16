import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("X daily check-in through Zernio", .serialized)
struct CheckInTests {
    private let accountsJSON = #"{"accounts":[{"_id":"zx1","platform":"twitter","username":"imsedhu","isActive":true}]}"#

    private func makeStore(via: String = "zernio", frequency: String = "daily") -> (AppStateStore, FakeZernio, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-checkin-\(UUID().uuidString)")
        let secrets = MemorySecretStore()
        secrets.set(AppStateStore.zernioKeyName, "sk_test")
        let store = AppStateStore(baseDir: tmp, secrets: secrets)
        let fake = FakeZernio()
        store.zernioTransport = fake.transport
        fake.reply("GET /api/v1/accounts", accountsJSON)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pc","status":"scheduled"}}"#)
        var doc = ExtensionSettingsDocument(data: nil)
        doc.set("mode", "auto")
        doc.set("dailyPost.enabled", true)
        doc.set("dailyPost.via", via)
        doc.set("dailyPost.frequency", frequency)
        doc.set("dailyPost.windowStart", "19:30")
        doc.set("dailyPost.windowEnd", "21:30")
        doc.set("dailyPost.template", "indie builder from india, happy to swap notes")
        doc.set("dailyPost.varyWithClaude", false)
        store.saveExtensionSettings(try! doc.data())
        return (store, fake, tmp)
    }

    private func today(_ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date())!
    }

    @Test("Schedules today's check-in once, inside the window, with the day as the one-time key")
    func schedulesOnce() async throws {
        let (store, fake, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let now = today(10)

        await store.scheduleCheckInIfDue(now: now, random: { 0.5 })

        let job = try #require(store.nextCheckIn)
        #expect(job.text == "indie builder from india, happy to swap notes")
        #expect(job.scheduledFor == today(20, 30))
        let post = try #require(fake.requests.first { $0.httpMethod == "POST" })
        #expect(post.value(forHTTPHeaderField: "Idempotency-Key") == "checkin-\(AppStateStore.dayKey(now, .current))")

        await store.scheduleCheckInIfDue(now: now.addingTimeInterval(3600), random: { 0.5 })
        #expect(fake.requests.filter { $0.httpMethod == "POST" }.count == 1)
    }

    @Test("Chrome mode, a passed window or Dry Run send nothing to Zernio")
    func sendsNothing() async {
        let (chrome, chromeFake, t1) = makeStore(via: "chrome")
        defer { try? FileManager.default.removeItem(at: t1) }
        await chrome.scheduleCheckInIfDue(now: today(10), random: { 0.5 })
        #expect(chromeFake.requests.isEmpty)

        let (late, lateFake, t2) = makeStore()
        defer { try? FileManager.default.removeItem(at: t2) }
        await late.scheduleCheckInIfDue(now: today(22), random: { 0.5 })
        #expect(lateFake.requests.isEmpty)
        #expect(late.config.checkInDay == AppStateStore.dayKey(today(22), .current))

        let (dry, dryFake, t3) = makeStore()
        defer { try? FileManager.default.removeItem(at: t3) }
        var doc = ExtensionSettingsDocument(data: dry.extensionSettingsData())
        doc.set("mode", "dry_run")
        dry.saveExtensionSettings(try! doc.data())
        await dry.scheduleCheckInIfDue(now: today(10), random: { 0.5 })
        #expect(dryFake.requests.isEmpty)
    }

    @Test("Time is at least 2 minutes out and never past the window end")
    func checkInTime() {
        let cal = Calendar.current
        #expect(AppStateStore.checkInTime(now: today(20), start: "19:30", end: "21:30", calendar: cal, random: { 0 }) == today(20, 2))
        #expect(AppStateStore.checkInTime(now: today(21, 29), start: "19:30", end: "21:30", calendar: cal, random: { 0.5 }) == nil)
        #expect(AppStateStore.checkInTime(now: today(9), start: "bad", end: "21:30", calendar: cal, random: { 0.5 }) == nil)
    }

    @Test("Cadence: at most 5 of the last 7 days")
    func cadence() {
        let cal = Calendar.current
        let now = Date()
        let days = (1...5).map { AppStateStore.dayKey(cal.date(byAdding: .day, value: -$0, to: now)!, cal) }
        #expect(!AppStateStore.checkInToday(recent: days, today: now, calendar: cal, random: { 0 }))
        #expect(AppStateStore.checkInToday(recent: Array(days.prefix(2)), today: now, calendar: cal, random: { 0.99 }))
        #expect(!AppStateStore.checkInToday(recent: Array(days.prefix(3)), today: now, calendar: cal, random: { 0.99 }))
    }

    @Test("Saving the X key moves the check-in to Zernio once, starting tomorrow; a Chrome choice stays")
    func defaultsToZernio() {
        let (store, _, tmp) = makeStore(via: "")
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.defaultCheckInToZernio()
        #expect(store.checkInViaZernio)
        #expect(store.config.checkInDay == AppStateStore.dayKey(Date(), .current))

        let (chrome, _, t2) = makeStore(via: "chrome")
        defer { try? FileManager.default.removeItem(at: t2) }
        chrome.defaultCheckInToZernio()
        #expect(!chrome.checkInViaZernio)
    }
}
