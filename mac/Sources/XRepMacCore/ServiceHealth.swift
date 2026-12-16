import Foundation

/// A paid service that is failing: a key it rejects, no credit left, or rate limits. Shown as a
/// banner until the next call to that service succeeds.
public struct ServiceIssue: Equatable, Sendable, Identifiable {
    public var id: String { service }
    public let service: String
    public let problem: String
    public let detail: String
    public let at: Date
    public let fix: String
}

public enum ServiceHealth {
    /// What went wrong, in plain words, or nil for an ordinary failure (such as a duplicate post)
    /// that says nothing about the key or the balance.
    public static func classify(status: Int?, message: String) -> String? {
        let m = message.lowercased()
        if status == 402 || ["credit balance", "insufficient", "balance is too low", "billing", "payment required", "out of credits", "quota", "usage limit", "spend limit", "spending limit"].contains(where: m.contains) {
            return "Out of credit or balance"
        }
        if status == 401 || status == 403 || ["invalid x-api-key", "invalid api key", "unauthorized", "authentication", "missing anthropic api key"].contains(where: m.contains) {
            return "Key not accepted"
        }
        if status == 429 || status == 529 || m.contains("rate limit") || m.contains("overloaded") {
            return "Rate limited or busy"
        }
        if status == nil, ["offline", "could not connect", "timed out", "network connection was lost", "hostname could not be found"].contains(where: m.contains) {
            return "Not reachable"
        }
        return nil
    }

    static func fix(for service: String) -> String {
        if service == "Claude" { return "Check the key and credit at console.anthropic.com, then Settings → Keys & folders." }
        return "Check the key and billing in the Zernio dashboard, then Settings → Keys & folders."
    }
}

extension AppStateStore {
    /// Records the outcome of a call to `service`: success clears its banner; a key, balance or
    /// rate-limit failure shows one.
    public func noteService(_ service: String, status: Int?, message: String?) {
        guard let message else {
            if serviceIssues[service] != nil { serviceIssues[service] = nil }
            return
        }
        guard let problem = ServiceHealth.classify(status: status, message: message) else { return }
        let firstTime = serviceIssues[service]?.problem != problem
        serviceIssues[service] = ServiceIssue(
            service: service, problem: problem, detail: String(message.prefix(160)), at: Date(), fix: ServiceHealth.fix(for: service)
        )
        if firstTime { log(level: .warn, source: service, message: "\(problem): \(message.prefix(160))") }
    }

    /// Routes Claude results to `noteService` (Zernio clients report on their own). Called once at launch.
    public func watchServices() {
        ClaudeService.observer = { [weak self] status, message in
            Task { @MainActor in self?.noteService("Claude", status: status, message: message) }
        }
    }
}
