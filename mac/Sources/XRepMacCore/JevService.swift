import Foundation

/// Calls TypeSafe Jev directly from the Mac app. Used to check that a saved Jev key works.
public enum JevService {
    public static let endpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!

    public static func testKey(_ key: String, session: URLSession = .shared) async -> (ok: Bool, message: String) {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body: [String: Any] = [
            "model": "jev-latest",
            "state": "Just launched our SaaS MVP for indie hackers! #buildinpublic",
            "questions": [
                "is_tech": [
                    "type": "noul",
                    "instructions": "The post is about tech, SaaS, or building in public.",
                ],
            ],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(code) {
                return (true, "Jev key works (HTTP \(code)).")
            }
            return (false, "Jev returned HTTP \(code): \(String(decoding: data.prefix(200), as: UTF8.self))")
        } catch {
            return (false, "Could not reach Jev: \(error.localizedDescription)")
        }
    }
}
