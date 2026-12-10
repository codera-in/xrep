import Foundation
import Network

public final class LocalBridgeServer: @unchecked Sendable {
    private var listener: NWListener?
    private let port: UInt16
    private let queue = DispatchQueue(label: "com.xrep.mac.bridge")
    private weak var store: AppStateStore?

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
            return
        }

        newListener.stateUpdateHandler = { [weak self] state in
            let running = (state == .ready)
            Task { @MainActor [weak self] in
                self?.store?.bridgeRunning = running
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

        if method == "OPTIONS" {
            return Self.httpResponse(status: "204 No Content", body: Data())
        }

        let urlComps = URLComponents(string: "http://127.0.0.1\(target)")
        let path = urlComps?.path ?? "/"

        guard let store else {
            return Self.jsonResponse(status: "503 Service Unavailable", object: ["ok": false])
        }

        if method == "GET" && path == "/health" {
            let ctx = await MainActor.run {
                store.extensionConnected = true
                store.lastExtensionPollAt = Date()
                return store.collectContext(days: 7)
            }
            let paused = await MainActor.run { store.cooldownRefusal() }
            return Self.jsonResponse(object: [
                "ok": true,
                "reposFound": ctx.repos.count,
                "sessionsFound": ctx.claudeHighlights.count,
                "paused": paused != nil,
                "pauseMessage": paused ?? "",
            ])
        }

        if method == "GET" && path == "/config" {
            let data: Data = await MainActor.run {
                let payload: [String: Any] = [
                    "ok": true,
                    "dryRun": store.config.dryRun,
                    "debugMode": store.config.debugMode,
                    "discoverySource": store.config.discoverySource,
                    "minFollowers": store.config.minFollowers,
                    "maxFollowers": store.config.maxFollowers,
                    "maxPostAgeHours": store.config.maxPostAgeHours,
                    "authorCooldownHours": store.config.authorCooldownHours,
                    "linkedinApprovalOnly": store.config.linkedinApprovalOnly,
                ]
                return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
            }
            return Self.httpResponse(status: "200 OK", body: data)
        }

        if method == "GET" && path == "/context" {
            let days = Int(urlComps?.queryItems?.first(where: { $0.name == "days" })?.value ?? "3") ?? 3
            let ctx = await MainActor.run { store.collectContext(days: max(1, min(14, days))) }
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

    private static func jsonResponse(status: String = "200 OK", object: Any) -> Data {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return httpResponse(status: status, body: data)
    }

    private static func httpResponse(status: String, body: Data) -> Data {
        let headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: application/json",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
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
