import Foundation

/// One post as Zernio reports it.
public struct ZernioPost: Equatable, Sendable {
    public let id: String
    /// scheduled, publishing, published, partial, failed, cancelled, draft…
    public let status: String
    public let postUrl: String?
    public let errorMessage: String?
    public let errorCategory: String?

    public var isPublished: Bool { status == "published" }
    /// Ended without publishing; Retry or Discard applies.
    public var isFailed: Bool { ["failed", "partial", "cancelled"].contains(status) }
}

/// One account connected in Zernio, as shown in the Settings → Accounts picker.
/// A LinkedIn company page is the member's connection plus the page's organization URN.
public struct ZernioAccount: Equatable, Sendable, Identifiable, Hashable {
    public let accountId: String
    public let name: String
    public let organizationUrn: String?
    /// Unique per choice: the connection alone, or the connection and one page.
    public var id: String { organizationUrn.map { "\(accountId)|\($0)" } ?? accountId }
    public init(accountId: String, name: String, organizationUrn: String? = nil) {
        self.accountId = accountId
        self.name = name
        self.organizationUrn = organizationUrn
    }
}

public enum ZernioError: LocalizedError, Equatable {
    case http(Int, String)
    case noXAccount
    case noLinkedInAccount
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .http(let code, let message): return "Zernio \(code): \(message)"
        case .noXAccount: return "No X account is connected in Zernio. Connect @imsedhu in the Zernio dashboard."
        case .noLinkedInAccount: return "No LinkedIn account is connected in Zernio. Connect it in the Zernio dashboard."
        case .badResponse: return "Zernio sent a reply XRep could not read."
        }
    }
}

/// Posts approved X drafts through Zernio (zernio.com), which publishes via X's official API.
/// The API key lives in the Keychain and is only ever sent in the Authorization header.
public struct ZernioClient: Sendable {
    /// Sends one request and returns the body and HTTP status. Tests put a fake here.
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    public static let baseURL = URL(string: "https://zernio.com/api/v1")!

    public static let urlSessionTransport: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// What X charges through Zernio, in US dollars: a plain post, and one with a link.
    public static let plainPostUsd = 0.015
    public static let linkPostUsd = 0.20

    let apiKey: String
    let transport: Transport
    /// "Zernio X" or "Zernio LinkedIn": which key, for warnings.
    let label: String

    /// Told about every call: (label, nil, nil) on success, else the status and message.
    public typealias Observer = @Sendable (_ label: String, _ status: Int?, _ message: String?) -> Void
    let observer: Observer?

    public init(apiKey: String, transport: @escaping Transport = ZernioClient.urlSessionTransport, label: String = "Zernio", observer: Observer? = nil) {
        self.apiKey = apiKey
        self.transport = transport
        self.label = label
        self.observer = observer
    }

    // MARK: calls

    /// Zernio's name for a platform.
    public static func zernioPlatform(_ platform: SocialPlatform) -> String {
        platform == .x ? "twitter" : "linkedin"
    }

    /// The connected X account: its Zernio id and handle.
    public func xAccount() async throws -> (id: String, username: String) {
        guard let acc = try await account(.x) else { throw ZernioError.noXAccount }
        return acc
    }

    /// The first connected account on `platform` (id and name), or nil when none is connected.
    public func account(_ platform: SocialPlatform) async throws -> (id: String, username: String)? {
        try await accounts(platform).first.map { ($0.accountId, $0.name) }
    }

    /// Every active account connected on `platform`: a personal profile, company pages…
    /// The workspace's prepaid balance in USD, or nil when it is not on balance billing.
    public func balance() async throws -> Double? {
        let obj = try await send("GET", Self.baseURL.appendingPathComponent("balance"))
        return Self.parseBalance(obj)
    }

    /// Reads `totalBalanceCents` / `balanceCents` (cents) or `balance` (dollars), at the top or under `balance`/`data`.
    static func parseBalance(_ obj: [String: Any]) -> Double? {
        for o in [obj, obj["balance"] as? [String: Any], obj["data"] as? [String: Any]].compactMap({ $0 }) {
            for key in ["totalBalanceCents", "balanceCents"] {
                if let c = (o[key] as? NSNumber)?.doubleValue { return c / 100 }
            }
            if let d = (o["balance"] as? NSNumber)?.doubleValue { return d }
            if let d = (o["amount"] as? NSNumber)?.doubleValue { return d }
        }
        return nil
    }

    public func accounts(_ platform: SocialPlatform) async throws -> [ZernioAccount] {
        let name = Self.zernioPlatform(platform)
        var comps = URLComponents(url: Self.baseURL.appendingPathComponent("accounts"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "platform", value: name)]
        let obj = try await send("GET", comps.url!)
        let list = (obj["accounts"] as? [[String: Any]]) ?? []
        let connected: [ZernioAccount] = list.compactMap { acc in
            guard (acc["isActive"] as? Bool) != false, (acc["platform"] as? String) == name, let id = acc["_id"] as? String else { return nil }
            let label = (acc["username"] as? String) ?? (acc["displayName"] as? String) ?? (acc["name"] as? String) ?? id
            return ZernioAccount(accountId: id, name: label)
        }
        guard platform == .linkedin else { return connected }
        // A LinkedIn connection also posts as every company page the member administers.
        var all: [ZernioAccount] = []
        for acc in connected {
            all.append(acc)
            all += (try? await organizations(accountId: acc.accountId, via: acc.name)) ?? []
        }
        return all
    }

    /// Zernio's engagement by weekday and UTC hour for the account's published posts (LinkedIn only:
    /// X analytics are not fetched, to save cost).
    public func bestTimes(platform: SocialPlatform, accountId: String?) async throws -> [BestTimeSlot] {
        var comps = URLComponents(url: Self.baseURL.appendingPathComponent("analytics/best-time"), resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "platform", value: Self.zernioPlatform(platform))]
            + (accountId.map { [URLQueryItem(name: "accountId", value: $0)] } ?? [])
        return Self.parseBestTimes(try await send("GET", comps.url!))
    }

    static func parseBestTimes(_ obj: [String: Any]) -> [BestTimeSlot] {
        ((obj["slots"] as? [[String: Any]]) ?? []).compactMap { s in
            guard let day = (s["day_of_week"] as? NSNumber)?.intValue, (0...6).contains(day),
                  let hour = (s["hour"] as? NSNumber)?.intValue, (0...23).contains(hour) else { return nil }
            return BestTimeSlot(dayOfWeek: day, hour: hour,
                                avgEngagement: (s["avg_engagement"] as? NSNumber)?.doubleValue ?? 0,
                                postCount: (s["post_count"] as? NSNumber)?.intValue ?? 0)
        }
    }

    /// The company pages a LinkedIn connection can post as.
    public func organizations(accountId: String, via: String) async throws -> [ZernioAccount] {
        let obj = try await send("GET", Self.baseURL.appendingPathComponent("accounts/\(accountId)/linkedin-organizations"))
        let orgs = (obj["organizations"] as? [[String: Any]]) ?? []
        return orgs.compactMap { org in
            let rawId = (org["id"] as? String) ?? (org["id"] as? Int).map(String.init)
            guard let orgId = rawId else { return nil }
            let orgName = (org["localizedName"] as? String) ?? (org["name"] as? String) ?? orgId
            return ZernioAccount(accountId: accountId, name: "\(orgName) (page, via \(via))", organizationUrn: "urn:li:organization:\(orgId)")
        }
    }

    /// Schedules `text` at `at`, given as wall-clock time in `timeZone`. A time already past
    /// publishes at once. `idempotencyKey` makes a repeated call return the same post, never a second one.
    /// `organizationUrn` posts as a LinkedIn company page the connected member administers.
    public func schedule(text: String, platform: SocialPlatform = .x, accountId: String, organizationUrn: String? = nil, at: Date, timeZone: TimeZone, idempotencyKey: String, imageUrl: String? = nil) async throws -> ZernioPost {
        var target: [String: Any] = ["platform": Self.zernioPlatform(platform), "accountId": accountId]
        if let organizationUrn, !organizationUrn.isEmpty {
            target["platformSpecificData"] = ["organizationUrn": organizationUrn]
        }
        var body: [String: Any] = [
            "content": text,
            "platforms": [target],
            "scheduledFor": Self.wallClock(at, in: timeZone),
            "timezone": timeZone.identifier,
        ]
        if let imageUrl { body["mediaItems"] = [["type": "image", "url": imageUrl]] }
        let obj = try await send("POST", Self.baseURL.appendingPathComponent("posts"), body: body, idempotencyKey: idempotencyKey)
        return try Self.parsePost(obj)
    }

    /// Uploads a PNG to Zernio's media store and returns the URL a post uses: presign, then PUT the bytes.
    public func uploadImage(_ data: Data, filename: String) async throws -> String {
        let presign = try await send("POST", Self.baseURL.appendingPathComponent("media/presign"),
                                     body: ["filename": filename, "contentType": "image/png", "size": data.count])
        guard let up = (presign["uploadUrl"] as? String).flatMap(URL.init(string:)),
              let publicUrl = presign["publicUrl"] as? String else { throw ZernioError.badResponse }
        var put = URLRequest(url: up)
        put.httpMethod = "PUT"
        put.setValue("image/png", forHTTPHeaderField: "Content-Type")
        put.httpBody = data
        let (body, status) = try await transport(put)
        guard (200..<300).contains(status) else {
            throw ZernioError.http(status, "Image upload failed: \(String(decoding: body.prefix(120), as: UTF8.self))")
        }
        return publicUrl
    }

    /// Moves a post that has not published to a new time.
    public func reschedule(id: String, at: Date, timeZone: TimeZone) async throws {
        _ = try await send("PUT", Self.baseURL.appendingPathComponent("posts/\(id)"),
                           body: ["scheduledFor": Self.wallClock(at, in: timeZone), "timezone": timeZone.identifier])
    }

    public func post(id: String) async throws -> ZernioPost {
        try Self.parsePost(try await send("GET", Self.baseURL.appendingPathComponent("posts/\(id)")))
    }

    /// Runs a failed post again on Zernio's side. It is the same post, so it cannot appear twice.
    public func retry(id: String) async throws -> ZernioPost {
        try Self.parsePost(try await send("POST", Self.baseURL.appendingPathComponent("posts/\(id)/retry")))
    }

    /// Cancels a post that has not published. A post already gone (404) counts as cancelled.
    public func delete(id: String) async throws {
        do {
            _ = try await send("DELETE", Self.baseURL.appendingPathComponent("posts/\(id)"))
        } catch ZernioError.http(404, _) {
            return
        }
    }

    // MARK: helpers

    /// "2026-12-16T20:00:00" in `timeZone`, the form Zernio expects next to a timezone name.
    public static func wallClock(_ date: Date, in timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: date)
    }

    /// True when X will show a link: a URL or a bare domain such as officekit.app.
    public static func hasLink(_ text: String) -> Bool {
        let pattern = #"(https?://\S+)|(\b[a-z0-9-]+\.(app|in|com|io|dev|site|ai|co|org|net|so|xyz|me)\b)"#
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "$0.015", or "$0.20 · has a link".
    public static func costLabel(for text: String) -> String {
        hasLink(text) ? "$0.20 · has a link" : "$0.015"
    }

    static func parsePost(_ obj: [String: Any]) throws -> ZernioPost {
        guard let post = obj["post"] as? [String: Any], let id = post["_id"] as? String else { throw ZernioError.badResponse }
        let platforms = (post["platforms"] as? [[String: Any]]) ?? []
        let x = platforms.first
        return ZernioPost(
            id: id,
            status: (post["status"] as? String) ?? "",
            postUrl: x?["platformPostUrl"] as? String,
            errorMessage: x?["errorMessage"] as? String,
            errorCategory: x?["errorCategory"] as? String
        )
    }

    private func send(_ method: String, _ url: URL, body: [String: Any]? = nil, idempotencyKey: String? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = method
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let idempotencyKey { req.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let status: Int
        do {
            (data, status) = try await transport(req)
        } catch {
            observer?(label, nil, error.localizedDescription)
            throw error
        }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let message = (obj["error"] as? String) ?? (obj["message"] as? String) ?? String(decoding: data.prefix(200), as: UTF8.self)
            observer?(label, status, message)
            throw ZernioError.http(status, message)
        }
        observer?(label, nil, nil)
        return obj
    }
}
