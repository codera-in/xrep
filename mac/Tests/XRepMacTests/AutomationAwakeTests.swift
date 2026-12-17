import Foundation
import Testing
@testable import XRepMacCore

/// Never touches the real display: a fake keeper records hold and release.
final class FakeDisplayKeeper: DisplayKeeping {
    var isHolding = false
    var holds = 0
    func hold(reason: String) -> Bool { holds += 1; isHolding = true; return true }
    func release() { isHolding = false }
}

@MainActor
@Suite("Display kept awake during active hours, and the extension watchdog")
struct AutomationAwakeTests {
    private func makeStore(enabled: Bool = true, start: Int = 6, end: Int = 23) -> (AppStateStore, FakeDisplayKeeper, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-awake-\(UUID().uuidString)")
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        let keeper = FakeDisplayKeeper()
        store.displayKeeper = keeper
        let settings = #"{"enabled":\#(enabled),"activeHoursStart":\#(start),"activeHoursEnd":\#(end)}"#
        #expect(store.saveExtensionSettings(Data(settings.utf8)))
        return (store, keeper, tmp)
    }

    private func today(hour: Int, minute: Int = 0) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date())!
    }

    private func messages(_ store: AppStateStore, _ source: String) -> [String] {
        store.debugLogs.filter { $0.source == source }.map(\.message)
    }

    @Test("Active hours rule matches the extension's: inside, outside, all-day, overnight, switched off")
    func window() {
        let on = AutomationWindow(enabled: true, startHour: 6, endHour: 23)
        #expect(on.isActive(at: today(hour: 10)))
        #expect(!on.isActive(at: today(hour: 23, minute: 30)))
        #expect(!on.isActive(at: today(hour: 5)))
        #expect(AutomationWindow(enabled: true, startHour: 0, endHour: 0).isActive(at: today(hour: 23, minute: 30)))
        #expect(AutomationWindow(enabled: true, startHour: 22, endHour: 6).isActive(at: today(hour: 2)))
        #expect(!AutomationWindow(enabled: false, startHour: 0, endHour: 0).isActive(at: today(hour: 10)))
    }

    @Test("Holds the display in active hours, releases outside them and when automation is off")
    func display() {
        let (store, keeper, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.lastExtensionPollAt = today(hour: 10)

        store.checkAutomationAwake(now: today(hour: 10))
        #expect(keeper.isHolding)
        store.checkAutomationAwake(now: today(hour: 10, minute: 1))
        #expect(keeper.holds == 1)   // held once, not re-requested every check

        store.checkAutomationAwake(now: today(hour: 23, minute: 30))
        #expect(!keeper.isHolding)

        #expect(store.saveExtensionSettings(Data(#"{"enabled":false,"activeHoursStart":6,"activeHoursEnd":23}"#.utf8)))
        store.checkAutomationAwake(now: today(hour: 10))
        #expect(!keeper.isHolding)
        #expect(messages(store, "awake").count == 2)
    }

    @Test("Warns once when the extension is silent 10+ min in active hours, and logs when it is back")
    func watchdog() {
        let (store, _, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.lastExtensionPollAt = today(hour: 10, minute: 42)

        store.checkAutomationAwake(now: today(hour: 10, minute: 50))
        #expect(messages(store, "watchdog").isEmpty)

        store.checkAutomationAwake(now: today(hour: 10, minute: 53))
        store.checkAutomationAwake(now: today(hour: 11, minute: 30))
        let warned = messages(store, "watchdog")
        #expect(warned.count == 1)
        #expect(warned.first?.contains("Extension silent for 11 min") == true)

        store.lastExtensionPollAt = today(hour: 13, minute: 44)
        store.checkAutomationAwake(now: today(hour: 13, minute: 44))
        #expect(messages(store, "watchdog").first?.contains("Extension back after 182 min") == true)
        #expect(store.extensionSilentSince == nil)
    }

    @Test("No watchdog warning outside active hours")
    func quietAtNight() {
        let (store, _, tmp) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.lastExtensionPollAt = today(hour: 22, minute: 50)
        store.checkAutomationAwake(now: today(hour: 23, minute: 40))
        #expect(messages(store, "watchdog").isEmpty)
    }
}
