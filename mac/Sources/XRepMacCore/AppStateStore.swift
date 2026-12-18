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
    @Published public var repoCatalog: RepoCatalog
    var catalogScanning = false
    var dailyDrafting = false
    /// Writes one post. Defaults to Claude; tests put a fake here.
    public var draftWriter: DraftWriter = AppStateStore.claudeDraftWriter
    /// The Write plan board, and the writers it uses (tests put fakes here).
    @Published public var plan: WritePlan = WritePlan()
    /// Articles saved to the archive, newest first. Kept in their own file, so Clear plan never touches them.
    @Published public var articleArchive: [ArchivedArticle] = []
    /// XRep's own daily counts (replies, follow-backs, handshakes…), reported by the extension.
    @Published public var activity: [DayActivity] = []
    /// Drafts whose image is being made right now, and in which look (for the card's spinner).
    @Published public var imageWorking: [String: PostImageStyle] = [:]
    /// Caricature options waiting for the owner to pick one (files in the faces folder).
    @Published public var characterOptions: [String] = []
    @Published public var characterBusy = false
    /// Why the last character options failed, shown in Settings.
    @Published public var characterError: String?
    /// Services failing on a key, balance or rate limit, by service name ("Claude", "Zernio X"…).
    @Published public var serviceIssues: [String: ServiceIssue] = [:]
    public var angleWriter: AngleWriter = AppStateStore.claudeAngleWriter
    public var planPostWriter: PlanPostWriter = AppStateStore.claudePlanPostWriter
    public var articleWriter: ArticleWriter = AppStateStore.claudeArticleWriter
    public var articleSourceFinder: ArticleSourceFinder = AppStateStore.defaultArticleSourceFinder
    public var interviewWriter: InterviewWriter = AppStateStore.claudeInterviewWriter
    public var imageBriefWriter: ImageBriefWriter = AppStateStore.claudeImageBriefWriter
    /// Sends Zernio requests. Tests put a fake here so they never reach zernio.com.
    public var zernioTransport: ZernioClient.Transport = ZernioClient.urlSessionTransport
    /// The X account's Zernio id, looked up once per launch.
    var zernioAccountId: String?
    /// The personal LinkedIn account's Zernio id, looked up once per launch.
    var zernioLinkedInAccountId: String?
    var lastZernioCheckAt: Date?
    var zernioChecking = false
    var lastCheckInAttemptAt: Date?
    @Published public var statusMessage: String = "Ready"
    @Published public var bridgeRunning: Bool = false
    @Published public var extensionConnected: Bool = false
    @Published public var lastExtensionPollAt: Date?
    /// Drafts being sent to Zernio right now (the Schedule button shows a spinner).
    @Published public var scheduling: Set<String> = []
    /// The open tab in Review & Send (Write's "Open in Scheduled" switches it).
    @Published public var reviewTab: ReviewTab = .toReview
    /// Why Zernio refused a draft, shown on its card until it is scheduled.
    @Published public var scheduleErrors: [String: String] = [:]
    /// Drafts whose "Pick a time for me" is asking Zernio, and where each picked time came from.
    @Published public var pickingTime: Set<String> = []
    /// A new image in progress per draft: writing its prompt, then waiting for Draw image.
    @Published public var imageSteps: [String: ImageStep] = [:]
    @Published public var pickTimeNotes: [String: String] = [:]
    /// Zernio's best-time cells per account, with when they were fetched.
    var bestTimeCache: [String: (at: Date, slots: [BestTimeSlot])] = [:]
    @Published public var bookmarks: [BookmarkItem] = []
    @Published public var bookmarksEnriching: Bool = false
    @Published public var bookmarksTagging: Bool = false
    @Published public var interviewBusy: Bool = false
    /// After a failed Jev tagging run, the next one waits until this time.
    var bookmarkTagRetryAt: Date?
    /// After a failed automatic enrichment, the next try waits until this time.
    var bookmarkEnrichRetryAt: Date?
    /// Drafts whose Zernio request is on the wire; a second Schedule click waits for the first.
    var zernioInFlight: Set<String> = []
    /// When the app started: the watchdog's "last heard" before the first poll.
    public let startedAt = Date()
    /// Holds the display awake during active hours (a fake in tests).
    public var displayKeeper: DisplayKeeping = DisplayAssertion()
    /// Set while the watchdog has reported the extension silent, so it warns once per silence.
    public var extensionSilentSince: Date?

    let baseDir: URL
    public let secrets: SecretStore
    private var schedulerTask: Task<Void, Never>?
    private var contextCache: (at: Date, days: Int, ctx: BridgeContext)?
    private var contextScanning = false
    private static let contextCacheSeconds: TimeInterval = 300

    public init(baseDir: URL? = nil, secrets: SecretStore = KeychainSecretStore()) {
        self.secrets = secrets
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.baseDir = baseDir ?? appSupport.appendingPathComponent("XRepMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: self.baseDir, withIntermediateDirectories: true)

        self.config = Self.loadJSON(AppConfig.self, from: self.baseDir.appendingPathComponent("config.json")) ?? AppConfig()
        let loadedAccounts = Self.loadJSON([SocialAccountProfile].self, from: self.baseDir.appendingPathComponent("accounts.json"))
        self.accounts = (loadedAccounts?.isEmpty == false) ? loadedAccounts! : Self.defaultAccounts()
        self.drafts = Self.loadJSON([QueuedPostDraft].self, from: self.baseDir.appendingPathComponent("drafts.json")) ?? []
        self.plan = Self.loadJSON(WritePlan.self, from: self.baseDir.appendingPathComponent("plan.json")) ?? WritePlan()
        self.articleArchive = Self.loadJSON([ArchivedArticle].self, from: self.baseDir.appendingPathComponent(Self.archiveFile)) ?? []
        self.activity = Self.loadJSON([DayActivity].self, from: self.baseDir.appendingPathComponent("activity.json")) ?? []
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
        self.repoCatalog = Self.loadJSON(RepoCatalog.self, from: self.baseDir.appendingPathComponent("repo-catalog.json")) ?? RepoCatalog()
        self.bookmarks = Self.loadJSON([BookmarkItem].self, from: self.baseDir.appendingPathComponent("bookmarks.json")) ?? []
        // A failed enrichment with nothing saved gets another try (a cut-off reply once failed a whole batch).
        for i in bookmarks.indices where bookmarks[i].enrichmentStatus == .failed && bookmarks[i].summary.isEmpty {
            bookmarks[i].enrichmentStatus = .pending
        }
        if Self.cleanLinkedInHeaders(&self.bookmarks) > 0 { saveBookmarks() }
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

    func saveJSON<T: Encodable>(_ value: T, to filename: String) {
        let url = baseDir.appendingPathComponent(filename)
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func saveConfig() {
        // Keys are not saved here. They go to the Keychain only from their own Save buttons.
        saveJSON(config, to: "config.json")
        statusMessage = "Settings saved"
    }

    public func saveAccounts() { saveJSON(accounts, to: "accounts.json") }
    public func saveDrafts() { saveJSON(drafts, to: "drafts.json") }
    public func saveJobs() { saveJSON(Array(jobs.prefix(60)), to: "jobs.json") }
    public func saveUsage() { saveJSON(usage, to: "usage.json") }
    public func saveGrowthMetrics() { saveJSON(Array(growthMetrics.prefix(180)), to: "growth.json") }
    public func saveBookmarks() { saveJSON(bookmarks, to: "bookmarks.json") }

    public func startScheduler() {
        guard schedulerTask == nil else { return }
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard let self else { break }
                self.processDueScheduledDrafts()
                await self.tagUntaggedBookmarks()
                await self.autoEnrichBookmarks()
                self.syncBookmarksIfDue()
                await self.moveChromeJobsToZernio()
                self.defaultCheckInToZernio()
                await self.scheduleCheckInIfDue()
                self.failStuckJobs()
                await self.checkZernioPosts()
                self.refreshRepoCatalogIfStale()
                self.runDailyDraftsIfDue()
                self.checkAutomationAwake()
            }
        }
    }

    /// Sends each approved X draft whose time has come to the extension. Unapproved drafts wait for
    /// the owner; nothing is posted without Approve.
    public func processDueScheduledDrafts(now: Date = Date()) {
        // A draft scheduled on Zernio is Zernio's to publish; sending it to Chrome too would post it twice.
        let due = drafts.filter { draft in
            draft.approved == true && draft.platform == .x && draft.zernioPostId == nil && (draft.scheduledFor ?? now) <= now
        }
        for draft in due { enqueueBrowserPost(from: draft) }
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

    /// Scans the work folder and session folders for the context the drafts use. It reads files, so it
    /// runs off the main thread (see contextSnapshot). Keep it free of any main-actor state.
    nonisolated static func scanContext(
        days: Int,
        home: String,
        workBookmark: Data?,
        claudeBookmark: Data?,
        antigravityBookmark: Data?
    ) -> BridgeContext {
        let repos = GitAndClaudeReader.withBookmark(
            data: workBookmark,
            fallbackPath: "\(home)/Work"
        ) { url in
            // Every active repo: an account's chosen projects are picked out before the list is trimmed.
            GitAndClaudeReader.collectRepos(in: url, days: days, limit: nil)
        } ?? []

        let claudeHighlights = GitAndClaudeReader.withBookmark(
            data: claudeBookmark,
            fallbackPath: "\(home)/.claude/projects"
        ) { url in
            GitAndClaudeReader.collectClaudeHighlights(in: url, days: days)
        } ?? []

        let agyHighlights = GitAndClaudeReader.withBookmark(
            data: antigravityBookmark,
            fallbackPath: "\(home)/.gemini/antigravity/brain"
        ) { url in
            GitAndClaudeReader.collectAntigravityHighlights(in: url, days: days)
        } ?? []

        let highlights = Array((claudeHighlights + agyHighlights).prefix(20))

        return BridgeContext(
            repos: repos,
            claudeHighlights: highlights,
            generatedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
    }

    /// Synchronous scan on the main actor. Only for code already on the main actor that needs the result now.
    public func collectContext(days: Int = 3) -> BridgeContext {
        let ctx = Self.scanContext(
            days: days,
            home: FileManager.default.homeDirectoryForCurrentUser.path,
            workBookmark: config.workFolderBookmark,
            claudeBookmark: config.claudeFolderBookmark,
            antigravityBookmark: config.antigravityFolderBookmark
        )
        self.lastContext = ctx
        return ctx
    }

    /// The context, scanned off the main thread and cached for five minutes. A scan that is already
    /// running is not started again. The app stays responsive while folders are read.
    public func contextSnapshot(days: Int) async -> BridgeContext {
        if let cached = contextCache, cached.days == days, Date().timeIntervalSince(cached.at) < Self.contextCacheSeconds {
            return cached.ctx
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let work = config.workFolderBookmark
        let claude = config.claudeFolderBookmark
        let agy = config.antigravityFolderBookmark
        contextScanning = true
        let ctx = await Task.detached(priority: .utility) {
            Self.scanContext(days: days, home: home, workBookmark: work, claudeBookmark: claude, antigravityBookmark: agy)
        }.value
        contextScanning = false
        let folders = "work folder \(GitAndClaudeReader.bookmarkStatus(work)), Claude folder \(GitAndClaudeReader.bookmarkStatus(claude))"
        log(
            level: ctx.repos.isEmpty && ctx.claudeHighlights.isEmpty ? .warn : .info,
            source: "context",
            message: "Scan found \(ctx.repos.count) repos and \(ctx.claudeHighlights.count) session notes (\(folders))."
        )
        contextCache = (Date(), days, ctx)
        lastContext = ctx
        return ctx
    }

    /// Starts a background scan if none is cached or running. Never waits, so callers stay fast.
    public func refreshContextInBackground(days: Int) {
        guard !contextScanning else { return }
        Task { _ = await contextSnapshot(days: days) }
    }

    /// Repo and session counts from the cache, or zero before the first scan finishes.
    public func cachedContextCounts() -> (repos: Int, sessions: Int) {
        guard let cached = contextCache else { return (0, 0) }
        return (cached.ctx.repos.count, cached.ctx.claudeHighlights.count)
    }

    /// Synchronous: scans on the main actor. Prefer composeContextStringAsync from UI code.
    public func composeContextString(for account: SocialAccountProfile? = nil, days: Int = 3) -> (text: String, sourceLabel: String) {
        composeText(from: collectContext(days: days), for: account)
    }

    /// Reads the cached context (scanned off the main thread), so the UI stays responsive.
    public func composeContextStringAsync(for account: SocialAccountProfile? = nil, days: Int = 3) async -> (text: String, sourceLabel: String) {
        composeText(from: await contextSnapshot(days: days), for: account)
    }

    /// Material for a post on a typed topic: only the account's bio. No repos, sessions or notes.
    nonisolated public static func topicOnlyContext(for account: SocialAccountProfile?) -> String {
        guard let account, !account.bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
        return "Account Bio (\(account.label)):\n\(account.bio)"
    }

    func composeTextForTests(_ ctx: BridgeContext, for account: SocialAccountProfile?) -> String {
        composeText(from: ctx, for: account).text
    }

    private func composeText(from ctx: BridgeContext, for account: SocialAccountProfile?) -> (text: String, sourceLabel: String) {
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
        let filteredRepos = Array((allowedSet.isEmpty ? ctx.repos : ctx.repos.filter { $0.matches(allowedSet) })
            .prefix(GitAndClaudeReader.maxRepos))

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

    public func recordAnthropicUsage(inputTokens: Int, outputTokens: Int, model: String? = nil) {
        let today = Self.todayString()
        if usage.date != today {
            usage.date = today
            usage.anthropicInputTokensToday = 0
            usage.anthropicOutputTokensToday = 0
            usage.anthropicUsdToday = 0
            usage.jevEvalsToday = 0
            usage.jevUsdToday = 0
            usage.falUsdToday = 0
        }
        let cost = ClaudeService.estimateAnthropicUsd(model: model ?? config.claudeModel, inputTokens: inputTokens, outputTokens: outputTokens)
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

    /// Plain-text log file that holds every entry, for reading or sending with a bug report.
    /// Rotates to xrep-debug.log.1 when it passes 1 MB.
    public var debugLogFileURL: URL {
        baseDir.appendingPathComponent("xrep-debug.log")
    }

    private static let maxLogFileBytes = 1_000_000

    /// The last `count` lines of the debug log file (oldest first), for GET /logs.
    public func debugLogTail(_ count: Int) -> [String] {
        guard let text = try? String(contentsOf: debugLogFileURL, encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n", omittingEmptySubsequences: true).suffix(count).map(String.init))
    }

    private func appendToLogFile(_ entry: DebugLogEntry) {
        let formatter = ISO8601DateFormatter()
        let line = "\(formatter.string(from: entry.timestamp)) [\(entry.level.rawValue)] \(entry.source): \(entry.message)\n"
        let url = debugLogFileURL
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > Self.maxLogFileBytes {
            let rotated = url.deletingLastPathComponent().appendingPathComponent("xrep-debug.log.1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
        }
        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: url.path), let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    public func log(level: DebugLogLevel, source: String, message: String) {
        if level == .debug && !config.debugMode { return }
        let entry = DebugLogEntry(level: level, source: source, message: message)
        appendToLogFile(entry)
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
            dryRun: isDryRun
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

    /// Starts each account's daily counters from zero when the calendar day has changed.
    public func rolloverDailyCounters(now: Date = Date(), calendar: Calendar = .current) {
        let today = Self.dayKey(now, calendar)
        var changed = false
        for idx in accounts.indices where accounts[idx].counterDay != today {
            accounts[idx].counterDay = today
            accounts[idx].postsSentToday = 0
            accounts[idx].repliesSentToday = 0
            changed = true
        }
        if changed { saveAccounts() }
    }

    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    /// Per-account reply counts and caps for the extension's reply drafter.
    public func replyBudgets(now: Date = Date()) -> [ReplyBudget] {
        rolloverDailyCounters(now: now)
        return accounts.map {
            ReplyBudget(
                id: $0.id,
                platform: $0.platform,
                kind: $0.kind,
                label: $0.label,
                repliesSentToday: $0.repliesSentToday,
                dailyReplyCap: $0.dailyReplyCap
            )
        }
    }

    /// Counts one reply the extension typed into a box. Refused during a cooldown or over the daily cap.
    public func recordTypedReply(accountId: String, now: Date = Date()) -> TypedReplyResult {
        rolloverDailyCounters(now: now)
        if let refusal = cooldownRefusal(now: now) { return .paused(refusal) }
        guard let idx = accounts.firstIndex(where: { $0.id == accountId }) else { return .unknownAccount }
        if accounts[idx].repliesSentToday >= accounts[idx].dailyReplyCap { return .overCap }
        accounts[idx].repliesSentToday += 1
        accounts[idx].lastRunAt = now
        saveAccounts()
        let remaining = accounts[idx].dailyReplyCap - accounts[idx].repliesSentToday
        log(level: .info, source: "reply-drafter", message: "Typed reply counted for \(accounts[idx].label). \(remaining) left today.")
        return .recorded(remaining: remaining)
    }

    public func saveSafety() { saveJSON(safety, to: "safety.json") }

    /// Settings keys that hold secrets. They live in the secret store, never in the settings file.
    public static let secretSettingKeys = ["anthropicApiKey", "typesafeApiKey"]

    private var extensionSettingsURL: URL {
        baseDir.appendingPathComponent("extension-settings.json")
    }

    /// The extension's settings, as the Mac app stores them (a JSON object). Nil until first saved.
    /// A settings file from before keys moved to the Keychain is migrated here: its keys move to the
    /// secret store and the file is rewritten without them.
    public func extensionSettingsData() -> Data? {
        guard let raw = try? Data(contentsOf: extensionSettingsURL) else { return nil }
        guard var object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { return raw }
        if moveSecrets(&object),
           let clean = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
            try? clean.write(to: extensionSettingsURL, options: .atomic)
        }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Saves the settings JSON object. Rejects anything that is not an object or is over 256 KB.
    /// Secret keys go to the secret store; an empty value keeps the stored key.
    @discardableResult
    public func saveExtensionSettings(_ data: Data) -> Bool {
        guard data.count <= 256_000 else { return false }
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        _ = moveSecrets(&object)
        object.removeValue(forKey: "keysSaved")  // reported on GET only; never stored
        do {
            let clean = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
            try clean.write(to: extensionSettingsURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// True when a secret such as "anthropicApiKey" is saved. The value itself is never returned to the UI.
    public func hasSecret(_ name: String) -> Bool {
        !secrets.value(name).isEmpty
    }

    /// Moves each secret key out of the object into the secret store. A blank value does not overwrite a
    /// stored key. Returns true when the object held any secret key.
    private func moveSecrets(_ object: inout [String: Any]) -> Bool {
        var found = false
        for key in Self.secretSettingKeys where object[key] != nil {
            found = true
            if let text = (object[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                secrets.set(key, text)
                log(level: .info, source: "settings", message: "\(key) saved to the Keychain (value not logged)")
            }
            object.removeValue(forKey: key)
        }
        return found
    }

    /// Called with (title, body) when a platform warning pauses the controller. The app sets this to post a
    /// system notification; it stays nil in tests and headless use.
    public var notifyWarning: ((String, String) -> Void)?
    /// Called with (title, body) for good news, such as the day's drafts being ready.
    public var notifyInfo: ((String, String) -> Void)?

    /// Records a rate limit or verification challenge reported by the worker. Logged-out is not a strike.
    func recordWarning(source: String, reason: String, now: Date) {
        safety = SafetyPolicy.recordWarning(safety, now: now)
        saveSafety()
        statusMessage = cooldownRefusal(now: now) ?? "Paused after a platform warning"
        log(level: .error, source: source, message: "Platform warning (\(reason)). \(statusMessage)")
        notifyWarning?("XRep paused: \(source)", statusMessage)
    }

    public func markJobDispatched(id: String, now: Date = Date()) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            jobs[idx].status = .dispatched
            jobs[idx].updatedAt = now
            saveJobs()
        }
    }

    /// A job the extension collected but never reported on (it was reloaded or closed mid-post)
    /// counts as failed after this long. The longest post takes about 5 minutes.
    public static let stuckJobAfter: TimeInterval = 15 * 60
    public static let stuckJobMessage = "XRep stopped before reporting back. Check X before retrying."

    /// Marks dispatched jobs with no result after `stuckJobAfter` as failed, so they get Retry.
    /// Nothing is re-sent automatically: a post can only go out again on the owner's click.
    public func failStuckJobs(now: Date = Date()) {
        var changed = false
        for idx in jobs.indices where jobs[idx].status == .dispatched {
            let since = jobs[idx].updatedAt ?? jobs[idx].createdAt
            guard now.timeIntervalSince(since) > Self.stuckJobAfter else { continue }
            jobs[idx].status = .failed
            jobs[idx].resultMessage = Self.stuckJobMessage
            jobs[idx].updatedAt = now
            changed = true
            log(level: .error, source: jobs[idx].accountLabel, message: "\(jobs[idx].action.rawValue) failed: \(Self.stuckJobMessage)")
        }
        if changed { saveJobs() }
    }

    /// Puts a failed job back in line, in the current mode. Only failed jobs can be retried.
    public func retryJob(id: String, now: Date = Date()) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }), jobs[idx].status == .failed else { return }
        jobs[idx].status = .pending
        jobs[idx].dryRun = isDryRun
        jobs[idx].resultMessage = nil
        jobs[idx].updatedAt = now
        saveJobs()
        log(level: .info, source: jobs[idx].accountLabel, message: "\(jobs[idx].action.rawValue) queued again by Retry")
        statusMessage = "Queued again. XRep posts it within a minute."
    }

    /// Removes a failed job without posting it. Only failed jobs can be discarded.
    public func discardJob(id: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }), jobs[idx].status == .failed else { return }
        jobs.remove(at: idx)
        saveJobs()
    }

    public func completeJob(id: String, ok: Bool, message: String?, reason: String? = nil, now: Date = Date()) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[idx].status = ok ? .completed : .failed
        jobs[idx].resultMessage = message
        jobs[idx].updatedAt = now
        let job = jobs[idx]
        saveJobs()
        if !ok, reason == "rate_limited" || reason == "challenge" {
            recordWarning(source: job.accountLabel, reason: reason ?? "", now: now)
        }
        if ok {
            // Only a published post counts toward the daily post cap; a feed scan or a
            // bookmark sync used to use up one of the account's posts for the day.
            if job.action == .publishPost, let accIdx = accounts.firstIndex(where: { $0.id == job.accountId }) {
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
