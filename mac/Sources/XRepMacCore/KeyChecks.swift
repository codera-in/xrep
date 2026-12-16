import Foundation

/// Key tests for the research sources (Monid, Exa) and the balance where the service shares it.
/// Every result starts with "Connected" when the key works, so Settings colours it green.
public enum KeyChecks {
    public static let monidBase = URL(string: "https://api.monid.ai/v1")!
    public static let exaBase = URL(string: "https://api.exa.ai")!

    public static func usd(_ v: Double) -> String { String(format: "$%.2f", v) }

    /// Monid: `whoami` checks the key and `wallet/balance` reads the money; neither is a paid run.
    public static func testMonid(key: String, transport: ZernioClient.Transport) async -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return "No Monid key saved. Save a key first." }
        do {
            let (who, whoStatus) = try await transport(get(monidBase.appendingPathComponent("auth/whoami"), bearer: key))
            guard (200..<300).contains(whoStatus) else { return "Monid test failed: \(problem(whoStatus, who))" }
            let user = ((json(who)["user"] as? [String: Any])?["username"] as? String).map { " as \($0)" } ?? ""
            let (bal, balStatus) = try await transport(get(monidBase.appendingPathComponent("wallet/balance"), bearer: key))
            guard (200..<300).contains(balStatus) else { return "Connected · Monid\(user) · balance unavailable (\(problem(balStatus, bal)))" }
            return "Connected · Monid\(user)" + monidBalanceText(json(bal))
        } catch {
            return "Monid test failed: \(error.localizedDescription)"
        }
    }

    static func monidBalanceText(_ obj: [String: Any]) -> String {
        guard let v = ((obj["balance"] as? [String: Any])?["value"] as? NSNumber)?.doubleValue else { return "" }
        let held = ((obj["held"] as? [String: Any])?["value"] as? NSNumber)?.doubleValue ?? 0
        return " · Balance \(usd(v))" + (held > 0 ? " (\(usd(held)) held)" : "")
    }

    /// Exa has no free key check and shares the balance only with a team-admin key, so the test is
    /// one Lite search with one result (about $0.004).
    public static func testExa(key: String, transport: ZernioClient.Transport) async -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return "No Exa key saved. Save a key first." }
        var req = URLRequest(url: exaBase.appendingPathComponent("search"))
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": "data protection news", "type": "lite", "numResults": 1])
        do {
            let (data, status) = try await transport(req)
            guard (200..<300).contains(status) else { return "Exa test failed: \(problem(status, data))" }
            let cost = ((json(data)["costDollars"] as? [String: Any])?["total"] as? NSNumber).map { " · this test cost $\(String(format: "%.4f", $0.doubleValue))" } ?? ""
            return "Connected · Exa\(cost) · balance: see dashboard.exa.ai"
        } catch {
            return "Exa test failed: \(error.localizedDescription)"
        }
    }

    public static let monidKeyName = "monidApiKey"
    public static let exaKeyName = "exaApiKey"

    private static func get(_ url: URL, bearer: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        return req
    }

    private static func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// A short reason: the service's message when it gives one, named for key and balance problems.
    static func problem(_ status: Int, _ data: Data) -> String {
        let obj = json(data)
        let msg = (obj["message"] as? String) ?? (obj["error"] as? String) ?? ((obj["error"] as? [String: Any])?["message"] as? String) ?? String(decoding: data.prefix(120), as: UTF8.self)
        if let named = ServiceHealth.classify(status: status, message: msg) { return "\(named) (\(status))" }
        return "HTTP \(status) \(msg)"
    }
}

extension AppStateStore {
    /// Uses the Zernio transport so tests never reach the real services.
    public func testMonid() async -> String {
        await KeyChecks.testMonid(key: secrets.value(KeyChecks.monidKeyName), transport: zernioTransport)
    }

    public func testExa() async -> String {
        await KeyChecks.testExa(key: secrets.value(KeyChecks.exaKeyName), transport: zernioTransport)
    }
}
