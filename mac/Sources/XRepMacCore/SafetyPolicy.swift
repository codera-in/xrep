import Foundation

/// Persisted circuit-breaker state. A "strike" is a rate limit or verification challenge reported by the
/// browser worker. The controller owns this state; the worker only reports what X or LinkedIn showed.
public struct SafetyState: Codable, Sendable, Equatable {
    public var strikes: Int
    public var lastStrikeAt: Date?
    public var cooldownUntil: Date?

    public init(strikes: Int = 0, lastStrikeAt: Date? = nil, cooldownUntil: Date? = nil) {
        self.strikes = strikes
        self.lastStrikeAt = lastStrikeAt
        self.cooldownUntil = cooldownUntil
    }
}

public enum SafetyPolicy {
    public static let baseHours: Double = 48
    public static let maxHours: Double = 336
    public static let decayDays: Double = 14

    private static let hourSeconds: TimeInterval = 3600
    private static let daySeconds: TimeInterval = 24 * 3600

    /// Hours of pause for the next warning, given the strikes already on record (doubling, capped).
    public static func nextPauseHours(strikes: Int) -> Double {
        min(maxHours, baseHours * pow(2, Double(max(0, strikes))))
    }

    public static func isCoolingDown(_ state: SafetyState, now: Date) -> Bool {
        guard let until = state.cooldownUntil else { return false }
        return now < until
    }

    /// Forgives one strike per `decayDays` of clean time. Clean time counts from the later of the last
    /// strike and the end of its pause, so time spent paused is not clean.
    public static func decay(_ state: SafetyState, now: Date) -> SafetyState {
        guard let lastStrike = state.lastStrikeAt else { return state }
        let cleanSince = max(lastStrike, state.cooldownUntil ?? lastStrike)
        let elapsed = now.timeIntervalSince(cleanSince)
        let period = decayDays * daySeconds
        guard elapsed >= period else { return state }
        let forgiven = Int(elapsed / period)
        var next = state
        next.strikes = max(0, state.strikes - forgiven)
        next.lastStrikeAt = cleanSince.addingTimeInterval(Double(forgiven) * period)
        return next
    }

    /// Records one more strike after decay, with the pause that goes with it.
    public static func registerStrike(_ state: SafetyState, now: Date) -> SafetyState {
        let decayed = decay(state, now: now)
        let hours = nextPauseHours(strikes: decayed.strikes)
        return SafetyState(
            strikes: decayed.strikes + 1,
            lastStrikeAt: now,
            cooldownUntil: now.addingTimeInterval(hours * hourSeconds)
        )
    }

    /// A warning that arrives during an active pause is the same incident and does not escalate.
    public static func recordWarning(_ state: SafetyState, now: Date) -> SafetyState {
        if isCoolingDown(state, now: now) { return state }
        return registerStrike(state, now: now)
    }
}
