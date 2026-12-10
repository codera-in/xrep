import Foundation

@MainActor
public final class AppStateStore: ObservableObject {
    @Published public var config: AppConfig
    @Published public var accounts: [SocialAccountProfile]
    @Published public var drafts: [QueuedPostDraft]
    @Published public var jobs: [ExtensionJob]
    @Published public var safety: SafetyState
    @Published public var usage: ApiUsageSummary
    @Published public var debugLogs: [DebugLogEntry]
    @Published public var growthMetrics: [GrowthMetricEntry]
    @Published public var hooks: [String] = []
    @Published public var lastContext: BridgeContext?
    @Published public var anthropicApiKey: String
    @Published public var typesafeApiKey: String
    @Published public var statusMessage: String = "Ready"
    @Published public var bridgeRunning: Bool = false
    @Published public var extensionConnected: Bool = false
    @Published public var lastExtensionPollAt: Date?

    private let baseDir: URL
    private var schedulerTask: Task<Void, Never>?

    public init(baseDir: URL? = nil) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.baseDir = baseDir ?? appSupport.appendingPathComponent("XRepMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.baseDir, withIntermediateDirectories: true)

        self.config = Self.loadJSON(AppConfig.self, from: self.baseDir.appendingPathComponent("config.json")) ?? AppConfig()
        let loadedAccounts = Self.loadJSON([SocialAccountProfile].self, from: self.baseDir.appendingPathComponent("accounts.json"))
        self.accounts = (loadedAccounts?.isEmpty == false) ? loadedAccounts! : Self.defaultAccounts()
        self.drafts = Self.loadJSON([QueuedPostDraft].self, from: self.baseDir.appendingPathComponent("drafts.json")) ?? []
        self.jobs = Self.loadJSON([ExtensionJob].self, from: self.baseDir.appendingPathComponent("jobs.json")) ?? []
        self.safety = Self.loadJSON(SafetyState.self, from: self.baseDir.appendingPathComponent("safety.json")) ?? SafetyState()

        let today = Self.todayString()
        let loadedUsage = Self.loadJSON(ApiUsageSummary.self, from: self.baseDir.appendingPathComponent("usage.json"))
        if let loadedUsage, loadedUsage.date == today {
            self.usage = loadedUsage
        } else {
            var fresh = ApiUsageSummary(date: today)
            fresh.anthropicUsd30d = loadedUsage?.anthropicUsd30d ?? 0
            fresh.jevUsd30d = loadedUsage?.jevUsd30d ?? 0
            self.usage = fresh
        }

        self.debugLogs = Self.loadJSON([DebugLogEntry].self, from: self.baseDir.appendingPathComponent("debug_logs.json")) ?? []
        self.growthMetrics = Self.loadJSON([GrowthMetricEntry].self, from: self.baseDir.appendingPathComponent("growth.json")) ?? []
        self.anthropicApiKey = KeychainStore.load(key: "anthropic_api_key")
        self.typesafeApiKey = KeychainStore.load(key: "typesafe_api_key")
    }

    public static func defaultAccounts() -> [SocialAccountProfile] {
        [
            SocialAccountProfile(
                id: "x-personal",
                platform: .x,
                kind: .personal,
                label: "X · Personal",
                targetHandleOrUrl: "",
                assignedRepos: [],
                bio: "Indie software builder shipping developer tools and AI products in public.",
                personaPrompt: "Casual, authentic indie builder. All lowercase, 1-2 varied emojis, zero hashtags, zero AI clichés.",
                dailyPostCap: 2,
                dailyReplyCap: 30
            ),
            SocialAccountProfile(
                id: "li-personal",
                platform: .linkedin,
                kind: .personal,
                label: "LinkedIn · Personal",
                targetHandleOrUrl: "https://www.linkedin.com/feed/",
                assignedRepos: [],
                bio: "Founder & software engineer building products in public.",
                personaPrompt: "Thoughtful founder voice: structured short paragraphs, clear engineering lesson, professional-casual.",
                dailyPostCap: 1,
                dailyReplyCap: 5
            ),
        ]
    }

    public static func todayString(date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: date)
    }

    private static func loadJSON<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func saveJSON<T: Encodable>(_ value: T, to filename: String) {
        let url = baseDir.appendingPathComponent(filename)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func saveConfig() {
        saveJSON(config, to: "config.json")
        KeychainStore.save(key: "anthropic_api_key", value: anthropicApiKey)
        KeychainStore.save(key: "typesafe_api_key", value: typesafeApiKey)
        statusMessage = "Settings saved"
    }

    public func saveAccounts() { saveJSON(accounts, to: "accounts.json") }
    public func saveDrafts() { saveJSON(drafts, to: "drafts.json") }
    public func saveJobs() { saveJSON(Array(jobs.prefix(60)), to: "jobs.json") }
    public func saveUsage() { saveJSON(usage, to: "usage.json") }
    public func saveGrowthMetrics() { saveJSON(Array(growthMetrics.prefix(180)), to: "growth.json") }

    public func startScheduler() {
        guard schedulerTask == nil else { return }
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self else { break }
                self.processDueScheduledDrafts()
            }
        }
    }

    public func processDueScheduledDrafts(now: Date = Date()) {
        let due = drafts.filter { draft in
            guard let scheduledFor = draft.scheduledFor else { return false }
            return scheduledFor <= now
        }
        guard let firstDue = due.first else { return }
        statusMessage = "Draft due: '\(firstDue.title)' — click Copy & Open in Approval Queue"
        log(level: .info, source: firstDue.accountLabel, message: "Scheduled draft '\(firstDue.title)' is ready for manual Copy & Open.")
    }

    public func markDraftOpenedManually(_ draft: QueuedPostDraft) {
        if let accIdx = accounts.firstIndex(where: { $0.id == draft.accountId }) {
            accounts[accIdx].postsSentToday += 1
            accounts[accIdx].lastRunAt = Date()
            saveAccounts()
        }
        drafts.removeAll { $0.id == draft.id }
        saveDrafts()
        log(level: .info, source: draft.accountLabel, message: "Copied '\(draft.title)' to clipboard and opened composer.")
        statusMessage = "Copied '\(draft.title)' — paste (⌘V) & post in browser"
    }

    public func collectContext(days: Int = 3) -> BridgeContext {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let repos = GitAndClaudeReader.withBookmark(
            data: config.workFolderBookmark,
            fallbackPath: "\(home)/Work"
        ) { url in
            GitAndClaudeReader.collectRepos(in: url, days: days)
        } ?? []

        let claudeHighlights = GitAndClaudeReader.withBookmark(
            data: config.claudeFolderBookmark,
            fallbackPath: "\(home)/.claude/projects"
        ) { url in
            GitAndClaudeReader.collectClaudeHighlights(in: url, days: days)
        } ?? []

        let agyHighlights = GitAndClaudeReader.withBookmark(
            data: config.antigravityFolderBookmark,
            fallbackPath: "\(home)/.gemini/antigravity/brain"
        ) { url in
            GitAndClaudeReader.collectAntigravityHighlights(in: url, days: days)
        } ?? []

        let highlights = Array((claudeHighlights + agyHighlights).prefix(20))

        let ctx = BridgeContext(
            repos: repos,
            claudeHighlights: highlights,
            generatedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        self.lastContext = ctx
        return ctx
    }

    public func composeContextString(for account: SocialAccountProfile? = nil, days: Int = 3) -> (text: String, sourceLabel: String) {
        let ctx = collectContext(days: days)
        var parts: [String] = []
        var sources: [String] = []

        if let account, !account.bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Account Bio (\(account.label)):\n\(account.bio)")
            sources.append(account.label)
        }
        if !config.manualNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Session Notes:\n\(config.manualNotes)")
            sources.append("Notes")
        }

        let allowedSet = Set((account?.assignedRepos ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let filteredRepos = allowedSet.isEmpty
            ? ctx.repos
            : ctx.repos.filter { allowedSet.contains($0.name.lowercased()) }

        if !filteredRepos.isEmpty {
            let repoLines = filteredRepos.map { "- \($0.name) [\($0.techStack.joined(separator: ", "))]: \($0.recentCommits.prefix(5).joined(separator: " | "))" }.joined(separator: "\n")
            parts.append("Recent Git Commits:\n\(repoLines)")
            sources.append("Git (\(filteredRepos.count))")
        }
        if !ctx.claudeHighlights.isEmpty {
            let hl = ctx.claudeHighlights.prefix(8).map { "- \($0)" }.joined(separator: "\n")
            parts.append("Claude & Antigravity Sessions:\n\(hl)")
            sources.append("Sessions (\(ctx.claudeHighlights.count))")
        }
        return (parts.joined(separator: "\n\n"), sources.joined(separator: " + "))
    }

    public func recordAnthropicUsage(inputTokens: Int, outputTokens: Int) {
        let today = Self.todayString()
        if usage.date != today {
            usage.date = today
            usage.anthropicInputTokensToday = 0
            usage.anthropicOutputTokensToday = 0
            usage.anthropicUsdToday = 0
            usage.jevEvalsToday = 0
            usage.jevUsdToday = 0
        }
        let cost = ClaudeService.estimateAnthropicUsd(model: config.claudeModel, inputTokens: inputTokens, outputTokens: outputTokens)
        usage.anthropicInputTokensToday += inputTokens
        usage.anthropicOutputTokensToday += outputTokens
        usage.anthropicUsdToday += cost
        usage.anthropicUsd30d += cost
        saveUsage()
    }

    public func recordJevUsage(evals: Int = 1) {
        let cost = Double(evals) * 0.0003
        usage.jevEvalsToday += evals
        usage.jevUsdToday += cost
        usage.jevUsd30d += cost
        saveUsage()
    }

    public func log(level: DebugLogLevel, source: String, message: String) {
        if level == .debug && !config.debugMode { return }
        let entry = DebugLogEntry(level: level, source: source, message: message)
        debugLogs.insert(entry, at: 0)
        if debugLogs.count > 200 { debugLogs = Array(debugLogs.prefix(200)) }
        saveJSON(debugLogs, to: "debug_logs.json")
    }

    public func clearDebugLogs() {
        debugLogs.removeAll()
        saveJSON(debugLogs, to: "debug_logs.json")
    }

    public func diagnosticBundle() -> String {
        debugLogs.prefix(100).map { entry in
            "[\(entry.timestamp.formatted(date: .omitted, time: .standard))] \(entry.level.rawValue) [\(entry.source)] \(entry.message)"
        }.joined(separator: "\n")
    }

    public func enqueueBrowserPost(from draft: QueuedPostDraft) {
        let job = ExtensionJob(
            accountId: draft.accountId,
            accountLabel: draft.accountLabel,
            platform: draft.platform,
            action: .publishPost,
            text: draft.postText,
            targetUrl: draft.targetUrl,
            dryRun: config.dryRun
        )
        jobs.insert(job, at: 0)
        drafts.removeAll { $0.id == draft.id }
        saveDrafts()
        saveJobs()
        statusMessage = "Queued \(draft.accountLabel) job for browser extension"
    }

    /// Jobs the worker may run now. Nothing is handed out during a cooldown.
    public func pendingJobs(now: Date = Date()) -> [ExtensionJob] {
        if SafetyPolicy.isCoolingDown(safety, now: now) { return [] }
        return jobs.filter { $0.status == .pending }
    }

    /// The message to show when an action is refused because of a cooldown, or nil when it may run.
    public func cooldownRefusal(now: Date = Date()) -> String? {
        guard SafetyPolicy.isCoolingDown(safety, now: now), let until = safety.cooldownUntil else { return nil }
        let when = until.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        return "Paused until \(when) after a platform warning (strike \(safety.strikes))."
    }

    public func saveSafety() { saveJSON(safety, to: "safety.json") }

    /// Called with (title, body) when a platform warning pauses the controller. The app sets this to post a
    /// system notification; it stays nil in tests and headless use.
    public var notifyWarning: ((String, String) -> Void)?

    /// Records a rate limit or verification challenge reported by the worker. Logged-out is not a strike.
    private func recordWarning(source: String, reason: String, now: Date) {
        safety = SafetyPolicy.recordWarning(safety, now: now)
        saveSafety()
        statusMessage = cooldownRefusal(now: now) ?? "Paused after a platform warning"
        log(level: .error, source: source, message: "Platform warning (\(reason)). \(statusMessage)")
        notifyWarning?("XRep paused: \(source)", statusMessage)
    }

    public func markJobDispatched(id: String) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            jobs[idx].status = .dispatched
            saveJobs()
        }
    }

    public func completeJob(id: String, ok: Bool, message: String?, reason: String? = nil, now: Date = Date()) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[idx].status = ok ? .completed : .failed
        jobs[idx].resultMessage = message
        let job = jobs[idx]
        saveJobs()
        if !ok, reason == "rate_limited" || reason == "challenge" {
            recordWarning(source: job.accountLabel, reason: reason ?? "", now: now)
        }
        if ok {
            if let accIdx = accounts.firstIndex(where: { $0.id == job.accountId }) {
                accounts[accIdx].postsSentToday += 1
                accounts[accIdx].lastRunAt = Date()
                saveAccounts()
            }
            log(level: .info, source: job.accountLabel, message: "\(job.action.rawValue) succeeded: \(message ?? "ok")")
            statusMessage = "Browser executed \(job.accountLabel) job"
        } else {
            log(level: .error, source: job.accountLabel, message: "\(job.action.rawValue) failed: \(message ?? "unknown error")")
            statusMessage = "Browser job failed: \(message ?? "error")"
        }
    }
}
