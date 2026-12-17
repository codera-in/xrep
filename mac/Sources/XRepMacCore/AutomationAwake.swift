import Foundation
import IOKit.pwr_mgt

/// Keeps the display from idling off while automation should run. With the screen off, macOS and
/// Chrome stop drawing X's page and throttle the extension, so every track stalls (Dec 17 2026:
/// nothing ran from 10:42 to 13:44 while the display was off; the Mac itself never slept).
public protocol DisplayKeeping: AnyObject {
    var isHolding: Bool { get }
    func hold(reason: String) -> Bool
    func release()
}

/// The real one: a "prevent idle display sleep" power assertion (what a playing video holds).
public final class DisplayAssertion: DisplayKeeping {
    private var id: IOPMAssertionID = 0
    public private(set) var isHolding = false

    public init() {}

    public func hold(reason: String) -> Bool {
        guard !isHolding else { return true }
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        isHolding = result == kIOReturnSuccess
        return isHolding
    }

    public func release() {
        guard isHolding else { return }
        IOPMAssertionRelease(id)
        isHolding = false
    }

    deinit { release() }
}

/// When automation should be running: the Automation switch is on and the hour is inside the
/// active hours (same rule as the extension's scheduler: equal start and end means all day).
public struct AutomationWindow: Equatable, Sendable {
    public var enabled: Bool
    public var startHour: Int
    public var endHour: Int

    public init(enabled: Bool, startHour: Int, endHour: Int) {
        self.enabled = enabled
        self.startHour = startHour
        self.endHour = endHour
    }

    public func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled else { return false }
        let h = calendar.component(.hour, from: date)
        if startHour == endHour { return true }
        if startHour < endHour { return h >= startHour && h < endHour }
        return h >= startHour || h < endHour
    }

    /// From the extension settings file; nil when there is none yet (nothing to keep awake for).
    static func from(settings data: Data?) -> AutomationWindow? {
        guard let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return AutomationWindow(enabled: obj["enabled"] as? Bool ?? false,
                                startHour: (obj["activeHoursStart"] as? NSNumber)?.intValue ?? 8,
                                endHour: (obj["activeHoursEnd"] as? NSNumber)?.intValue ?? 23)
    }
}

extension AppStateStore {
    /// How long the extension may stay silent during active hours before the log says so.
    public static let extensionSilenceLimit: TimeInterval = 10 * 60

    /// Runs on the scheduler loop: holds or releases the display, and watches for a silent extension.
    public func checkAutomationAwake(now: Date = Date()) {
        let active = AutomationWindow.from(settings: extensionSettingsData())?.isActive(at: now) ?? false

        if active, !displayKeeper.isHolding {
            if displayKeeper.hold(reason: "XRep automation runs in Chrome, which stalls while the display is off") {
                log(level: .info, source: "awake", message: "Keeping the display awake during active hours (automation on).")
            } else {
                log(level: .warn, source: "awake", message: "Could not keep the display awake; automation may stall while the screen is off.")
            }
        } else if !active, displayKeeper.isHolding {
            displayKeeper.release()
            log(level: .info, source: "awake", message: "Display may sleep again: outside active hours or automation off.")
        }

        // Watchdog: the extension polls the Mac every minute while Chrome is running it.
        let lastHeard = lastExtensionPollAt ?? startedAt
        let silent = now.timeIntervalSince(lastHeard)
        if active, silent >= Self.extensionSilenceLimit {
            if extensionSilentSince == nil {
                extensionSilentSince = lastHeard
                let at = lastHeard.formatted(date: .omitted, time: .shortened)
                log(level: .warn, source: "watchdog",
                    message: "Extension silent for \(Int(silent / 60)) min (last heard \(at)). Chrome may be closed, paused or throttled; display held awake: \(displayKeeper.isHolding).")
            }
        } else if let since = extensionSilentSince, silent < Self.extensionSilenceLimit {
            extensionSilentSince = nil
            log(level: .info, source: "watchdog", message: "Extension back after \(Int(now.timeIntervalSince(since) / 60)) min of silence.")
        }
    }
}
