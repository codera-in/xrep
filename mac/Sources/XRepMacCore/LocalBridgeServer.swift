import Foundation
import Network

public final class LocalBridgeServer: @unchecked Sendable {
    private var listener: NWListener?
    private let port: UInt16
    private let queue = DispatchQueue(label: "com.xrep.mac.bridge")
    private weak var store: AppStateStore?
    /// Where proxied Claude and Jev calls are sent. Tests swap in a session that fakes the upstream.
    public var upstream: URLSession = .shared

    /// Models the extension may ask for through the proxy. Keep in step with the Settings picker.
    public static let maxClaudeTokens = 4096
    public static let maxProxyBodyBytes = 64_000
    /// GET /logs: lines returned when no `tail` is given, and the most it returns.
    public static let logTailDefault = 50
    public static let logTailMax = 500

    public init(port: UInt16 = 4789, store: AppStateStore) {
        self.port = port
        self.store = store
    }

    public func start() {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let newListener = try? NWListener(using: params, on: nwPort) else {
            Task { @MainActor [weak self] in
                self?.store?.log(level: .error, source: "bridge", message: "could not open port \(self?.port ?? 0)")
            }
            return
        }

        newListener.stateUpdateHandler = { [weak self] state in
            let running = (state == .ready)
            Task { @MainActor [weak self] in
                self?.store?.bridgeRunning = running
                switch state {
                case .ready:
                    self?.store?.log(level: .info, source: "bridge", message: "listening on 127.0.0.1:\(self?.port ?? 0)")
                case .failed(let error):
                    self?.store?.log(level: .error, source: "bridge", message: "listener failed: \(error.localizedDescription)")
                default:
                    break
                }
            }
        }

        newListener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }

        newListener.start(queue: queue)
        self.listener = newListener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        Task { @MainActor [weak self] in
            self?.store?.bridgeRunning = false
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let raw = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            Task {
                let response = await self.routeRequest(raw: raw)
                conn.send(content: response, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
    }

    public func routeRequest(raw: String) async -> Data {
        let parts = raw.components(separatedBy: "\r\n\r\n")
        let headerBlock = parts.first ?? ""
        let bodyText = parts.count > 1 ? parts.dropFirst().joined(separator: "\r\n\r\n") : ""
        let firstLine = headerBlock.components(separatedBy: "\r\n").first ?? ""
        let tokens = firstLine.split(separator: " ")
        let method = tokens.first.map(String.init) ?? "GET"
        let target = tokens.count > 1 ? String(tokens[1]) : "/"

        // Only the XRep extension may talk to the bridge from a browser. A web page sends its own
        // Origin (https://...) and is refused on every route, including preflight. Requests with no
        // Origin come from local tools and are allowed.
        if let origin = Self.header("origin", in: headerBlock), !origin.hasPrefix("chrome-extension://") {
            return Self.jsonResponse(status: "403 Forbidden", object: ["ok": false, "error": "Origin not allowed"])
        }

        if method == "OPTIONS" {
            return Self.httpResponse(status: "204 No Content", body: Data())
        }

        let urlComps = URLComponents(string: "http://127.0.0.1\(target)")
        let path = urlComps?.path ?? "/"

        guard let store else {
            return Self.jsonResponse(status: "503 Service Unavailable", object: ["ok": false])
        }

        if method == "GET" && path == "/health" {
            // Never scans folders here. The counts come from the cache, and a refresh runs in the background.
            let counts = await MainActor.run { () -> (repos: Int, sessions: Int) in
                store.extensionConnected = true
                store.lastExtensionPollAt = Date()
                store.refreshContextInBackground(days: 7)
                return store.cachedContextCounts()
            }
            let paused = await MainActor.run { store.cooldownRefusal() }
            return Self.jsonResponse(object: [
                "ok": true,
                "reposFound": counts.repos,
                "sessionsFound": counts.sessions,
                "paused": paused != nil,
                "pauseMessage": paused ?? "",
            ])
        }

        // The last lines of the debug log, for debugging from a terminal on this Mac (the app is
        // sandboxed, so its log folder is not readable from outside). Localhost only, and web pages
        // are refused above by Origin.
        if method == "GET" && path == "/logs" {
            let tail = Int(urlComps?.queryItems?.first(where: { $0.name == "tail" })?.value ?? "") ?? Self.logTailDefault
            let lines = await MainActor.run { store.debugLogTail(max(1, min(Self.logTailMax, tail))) }
            return Self.jsonResponse(object: ["ok": true, "lines": lines])
        }

        // The check-in's real times, for the extension popup when the Mac posts it through Zernio.
        if method == "GET" && path == "/checkin" {
            return await MainActor.run { Self.jsonResponse(object: store.checkInStatus()) }
        }

        if method == "GET" && path == "/config" {
            let data: Data = await MainActor.run {
                // Mode, discovery source and filters live only in the settings file (GET /settings).
                // They used to be sent here too, and the copy overwrote the owner's choices.
                let payload: [String: Any] = [
                    "ok": true,
                    "debugMode": store.config.debugMode,
                ]
                return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            }
            return Self.httpResponse(status: "200 OK", body: data)
        }

        // Claude and Jev calls from the extension. The Mac app adds the key from the Keychain, so the
        // extension never holds a key.
        if method == "POST" && (path == "/claude/messages" || path == "/jev/systemone") {
            return await proxyRequest(path: path, bodyText: bodyText, store: store)
        }

        if method == "GET" && path == "/context" {
            let days = Int(urlComps?.queryItems?.first(where: { $0.name == "days" })?.value ?? "3") ?? 3
            let full = await store.contextSnapshot(days: max(1, min(14, days)))
            // The extension gets the most active repos only, as before.
            let ctx = BridgeContext(
                repos: Array(full.repos.prefix(GitAndClaudeReader.maxRepos)),
                claudeHighlights: full.claudeHighlights,
                generatedAt: full.generatedAt
            )
            let data = (try? JSONEncoder().encode(ctx)) ?? Data("{}".utf8)
            return Self.httpResponse(status: "200 OK", body: data)
        }

        if method == "GET" && path == "/jobs/pending" {
            let pending = await MainActor.run {
                store.extensionConnected = true
                store.lastExtensionPollAt = Date()
                let list = store.pendingJobs()
                for job in list { store.markJobDispatched(id: job.id) }
                return list
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = (try? encoder.encode(["jobs": pending])) ?? Data("{\"jobs\":[]}".utf8)
            return Self.httpResponse(status: "200 OK", body: data)
        }

        if method == "POST" && path.hasPrefix("/jobs/") && path.hasSuffix("/result") {
            let id = String(path.dropFirst("/jobs/".count).dropLast("/result".count))
            let obj = (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8))) as? [String: Any]
            let ok = (obj?["ok"] as? Bool) ?? false
            let msg = obj?["message"] as? String
            let reason = obj?["reason"] as? String
            await MainActor.run {
                store.completeJob(id: id, ok: ok, message: msg, reason: reason)
            }
            return Self.jsonResponse(object: ["ok": true])
        }

        // Settings without any secret values. "keysSaved" says which keys are in the Keychain.
        if method == "GET" && path == "/settings" {
            let data: Data = await MainActor.run {
                var doc = ExtensionSettingsDocument(data: store.extensionSettingsData())
                doc.set("keysSaved", [
                    "anthropicApiKey": store.hasSecret("anthropicApiKey"),
                    "typesafeApiKey": store.hasSecret("typesafeApiKey"),
                ])
                return (try? doc.data()) ?? Data("{}".utf8)
            }
            return Self.httpResponse(status: "200 OK", body: data)
        }

        if method == "PUT" && path == "/settings" {
            let saved = await MainActor.run { store.saveExtensionSettings(Data(bodyText.utf8)) }
            if !saved {
                return Self.jsonResponse(status: "400 Bad Request", object: ["ok": false, "error": "Settings must be a JSON object under 256 KB"])
            }
            return Self.jsonResponse(object: ["ok": true])
        }

        if method == "GET" && path == "/bookmarks/status" {
            let platformParam = urlComps?.queryItems?.first(where: { $0.name == "platform" })?.value
            let platform = platformParam.flatMap { SocialPlatform(rawValue: $0) }
            let snapshot: (total: Int, pending: Int, knownIds: [String]) = await MainActor.run {
                let total = store.bookmarks.count
                let pending = store.bookmarks.filter { $0.enrichmentStatus == .pending }.count
                let knownIds = store.knownBookmarkPostIds(platform: platform)
                return (total, pending, knownIds)
            }
            return Self.jsonResponse(object: [
                "ok": true,
                "total": snapshot.total,
                "pending": snapshot.pending,
                "knownIds": snapshot.knownIds,
            ])
        }

        if method == "POST" && path == "/bookmarks/ingest" {
            struct IngestEnvelope: Decodable {
                let items: [BookmarkIngestPayload]?
            }
            let data = Data(bodyText.utf8)
            let decoder = JSONDecoder()
            var payloads: [BookmarkIngestPayload] = []
            if let envelope = try? decoder.decode(IngestEnvelope.self, from: data), let items = envelope.items {
                payloads = items
            } else if let single = try? decoder.decode(BookmarkIngestPayload.self, from: data) {
                payloads = [single]
            } else {
                return Self.jsonResponse(status: "400 Bad Request", object: ["ok": false, "error": "Expected { items: [...] } or a bookmark payload"])
            }
            let result = await MainActor.run { store.ingestBookmarks(payloads) }
            let total = await MainActor.run { store.bookmarks.count }
            return Self.jsonResponse(object: [
                "ok": true,
                "added": result.added,
                "skipped": result.skipped,
                "total": total,
            ])
        }

        if method == "GET" && path == "/accounts/reply-budget" {
            let budgets = await MainActor.run { store.replyBudgets() }
            let paused = await MainActor.run { store.cooldownRefusal() }
            let accounts: [[String: Any]] = budgets.map {
                [
                    "id": $0.id,
                    "platform": $0.platform.rawValue,
                    "kind": $0.kind.rawValue,
                    "label": $0.label,
                    "repliesSentToday": $0.repliesSentToday,
                    "dailyReplyCap": $0.dailyReplyCap,
                ]
            }
            return Self.jsonResponse(object: [
                "ok": true,
                "paused": paused != nil,
                "pauseMessage": paused ?? "",
                "accounts": accounts,
            ])
        }

        if method == "POST" && path == "/drafts/typed" {
            let obj = (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8))) as? [String: Any]
            let accountId = (obj?["accountId"] as? String) ?? ""
            let result = await MainActor.run { store.recordTypedReply(accountId: accountId) }
            switch result {
            case .recorded(let remaining):
                return Self.jsonResponse(object: ["ok": true, "remaining": remaining])
            case .overCap:
                return Self.jsonResponse(status: "409 Conflict", object: ["ok": false, "reason": "cap"])
            case .paused(let message):
                return Self.jsonResponse(status: "409 Conflict", object: ["ok": false, "reason": "paused", "message": message])
            case .unknownAccount:
                return Self.jsonResponse(status: "404 Not Found", object: ["ok": false, "reason": "unknown_account"])
            }
        }

        // The extension's running totals for today (replies, follow-backs, handshakes…). Local only.
        if method == "POST" && path == "/stats" {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8))) as? [String: Any] else {
                return Self.jsonResponse(status: "400 Bad Request", object: ["ok": false, "error": "Expected a JSON object"])
            }
            await MainActor.run { store.recordExtensionStats(obj) }
            return Self.jsonResponse(object: ["ok": true])
        }

        if method == "POST" && path == "/telemetry" {
            let obj = (try? JSONSerialization.jsonObject(with: Data(bodyText.utf8))) as? [String: Any]
            let levelRaw = (obj?["level"] as? String) ?? "INFO"
            let source = (obj?["source"] as? String) ?? "extension"
            let message = (obj?["message"] as? String) ?? ""
            await MainActor.run {
                if !message.isEmpty {
                    let level = DebugLogLevel(rawValue: levelRaw.uppercased()) ?? .info
                    store.log(level: level, source: source, message: message)
                }
                if let jevEvals = obj?["jevEvals"] as? Int, jevEvals > 0 {
                    store.recordJevUsage(evals: jevEvals)
                }
            }
            return Self.jsonResponse(object: ["ok": true])
        }

        return Self.jsonResponse(status: "404 Not Found", object: ["ok": false, "error": "Not found"])
    }

    /// Value of one request header, matched case-insensitively. Nil when the header is absent.
    static func header(_ name: String, in headerBlock: String) -> String? {
        for line in headerBlock.components(separatedBy: "\r\n").dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0].trimmingCharacters(in: .whitespaces).lowercased() == name {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// Forwards one Claude or Jev request with the Keychain key. Claude requests are limited to the
    /// allowed models and token cap. A missing key is refused with reason "no_key" and nothing is sent.
    private func proxyRequest(path: String, bodyText: String, store: AppStateStore) async -> Data {
        // Debug log entries name the route, model, status and token counts. They never hold a key or prompt text.
        let isClaude = path == "/claude/messages"
        func refuse(_ reason: String, status: String, _ body: [String: Any]) async -> Data {
            await MainActor.run { store.log(level: .warn, source: "proxy", message: "\(path) refused: \(reason)") }
            return Self.jsonResponse(status: status, object: body)
        }

        guard bodyText.utf8.count <= Self.maxProxyBodyBytes,
              let body = try? JSONSerialization.jsonObject(with: Data(bodyText.utf8)) as? [String: Any] else {
            return await refuse("body is not a JSON object under 64 KB", status: "400 Bad Request", ["ok": false, "error": "body must be a JSON object under 64 KB"])
        }
        var model = ""
        var sendBody = Data(bodyText.utf8)
        if isClaude {
            model = body["model"] as? String ?? ""
            let maxTokens = (body["max_tokens"] as? NSNumber)?.intValue ?? 0
            guard ClaudeModels.isAllowed(model) else {
                return await refuse("model '\(model)' not allowed", status: "400 Bad Request", ["ok": false, "error": "model not allowed"])
            }
            guard (1...Self.maxClaudeTokens).contains(maxTokens) else {
                return await refuse("max_tokens \(maxTokens) out of range", status: "400 Bad Request", ["ok": false, "error": "max_tokens out of range"])
            }
        }

        let keyName = isClaude ? "anthropicApiKey" : "typesafeApiKey"
        let key = await MainActor.run { store.secrets.value(keyName).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !key.isEmpty else {
            return await refuse("no key saved (\(keyName))", status: "409 Conflict", ["ok": false, "reason": "no_key"])
        }
        if isClaude {
            // The extension names a family (or an old versioned ID); send the family's newest model.
            var resolved = body
            model = await ClaudeModels.resolve(model, apiKey: key, session: upstream)
            resolved["model"] = model
            if resolved["thinking"] == nil, let off = ClaudeModels.thinkingOff(for: model) { resolved["thinking"] = off }
            // The 5.5 models reject non-default sampling settings with HTTP 400, and older
            // extension builds still send temperature (Dec 18 2026).
            for k in ClaudeModels.droppedSamplingKeys { resolved.removeValue(forKey: k) }
            sendBody = (try? JSONSerialization.data(withJSONObject: resolved)) ?? sendBody
        }

        var req = URLRequest(url: URL(string: isClaude ? "https://api.anthropic.com/v1/messages" : "https://api.typesafe.ai/v1/systemone")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.httpBody = sendBody
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if isClaude {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await upstream.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 502
            if isClaude && code == 200 {
                let usage = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["usage"] as? [String: Any]
                let input = (usage?["input_tokens"] as? NSNumber)?.intValue ?? 0
                let output = (usage?["output_tokens"] as? NSNumber)?.intValue ?? 0
                await MainActor.run {
                    store.recordAnthropicUsage(inputTokens: input, outputTokens: output, model: model)
                    store.log(level: .info, source: "proxy", message: "\(path) ok model=\(model) in=\(input) out=\(output)")
                }
            } else if code == 200 {
                await MainActor.run { store.log(level: .info, source: "proxy", message: "\(path) ok") }
            } else {
                // Upstream error bodies are logged only in debug mode; they can be long.
                let snippet = String(decoding: data.prefix(300), as: UTF8.self)
                await MainActor.run {
                    store.log(level: .error, source: "proxy", message: "\(path) upstream HTTP \(code) model=\(model): \(ClaudeModels.errorMessage(data) ?? "no reason given")")
                    store.log(level: .debug, source: "proxy", message: "\(path) upstream body: \(snippet)")
                }
            }
            let status = code == 200 ? "200 OK" : "\(code) Upstream Error"
            return Self.httpResponse(status: status, body: data)
        } catch {
            await MainActor.run { store.log(level: .error, source: "proxy", message: "\(path) upstream unreachable: \(error.localizedDescription)") }
            return Self.jsonResponse(status: "502 Bad Gateway", object: ["ok": false, "error": "upstream unreachable"])
        }
    }

    private static func jsonResponse(status: String = "200 OK", object: Any) -> Data {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return httpResponse(status: status, body: data)
    }

    private static func httpResponse(status: String, body: Data) -> Data {
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, PUT, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type",
            "Content-Length: \(body.count)",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        var out = Data(headers.utf8)
        out.append(body)
        return out
    }
}
