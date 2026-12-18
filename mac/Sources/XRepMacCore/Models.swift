import Foundation

public enum SocialPlatform: String, Codable, CaseIterable, Sendable {
    case x
    case linkedin

    public var label: String {
        switch self {
        case .x: return "X"
        case .linkedin: return "LinkedIn"
        }
    }
}

public enum AccountKind: String, Codable, CaseIterable, Sendable {
    case personal
    case companyPage = "company_page"

    public var label: String {
        switch self {
        case .personal: return "Personal"
        case .companyPage: return "Company Page"
        }
    }
}

public struct SocialAccountProfile: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var platform: SocialPlatform
    public var kind: AccountKind
    public var label: String
    public var targetHandleOrUrl: String
    public var assignedRepos: [String]
    public var bio: String
    public var personaPrompt: String
    public var dailyPostCap: Int
    public var dailyReplyCap: Int
    public var postsSentToday: Int
    public var repliesSentToday: Int
    public var lastRunAt: Date?
    public var nextRunAt: Date?
    /// Calendar day (yyyy-M-d) the daily counters belong to. Counters reset when the day changes.
    public var counterDay: String?
    /// Daily drafts. Optional so accounts saved before this existed still load; see the computed values.
    public var autoDraft: Bool?
    public var postTimes: [String]?
    /// The day (yyyy-M-d) the daily drafts were last made, so they are made once a day.
    public var lastAutoDraftDay: String?
    /// The Zernio account this account posts as (from the platform's Zernio key). Nil uses the
    /// platform's first connected account, which only personal accounts may do.
    public var zernioAccountId: String?
    public var zernioAccountName: String?
    /// Set when this account is a LinkedIn company page posted through the member's connection.
    public var zernioOrganizationUrn: String?

    /// Whether XRep drafts this account's posts every day. On for personal accounts unless turned off.
    public var autoDraftOn: Bool {
        get { autoDraft ?? (kind == .personal) }
        set { autoDraft = newValue }
    }

    /// When the day's posts go out, as "HH:mm". One draft is made per time, up to the posts-per-day cap.
    public var draftTimes: [String] {
        get {
            let saved = (postTimes ?? []).filter { Self.minutes(of: $0) != nil }
            if !saved.isEmpty { return saved }
            return platform == .x ? ["10:00", "20:00"] : ["09:30"]
        }
        set { postTimes = newValue }
    }

    /// "20:00" → 1200 minutes after midnight, or nil when it is not a valid time.
    public static func minutes(of time: String) -> Int? {
        let parts = time.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    public init(
        id: String = UUID().uuidString,
        platform: SocialPlatform,
        kind: AccountKind = .personal,
        label: String,
        targetHandleOrUrl: String,
        assignedRepos: [String] = [],
        bio: String = "",
        personaPrompt: String = "",
        dailyPostCap: Int = 2,
        dailyReplyCap: Int = 10,
        postsSentToday: Int = 0,
        repliesSentToday: Int = 0,
        lastRunAt: Date? = nil,
        nextRunAt: Date? = nil,
        counterDay: String? = nil
    ) {
        self.id = id
        self.platform = platform
        self.kind = kind
        self.label = label
        self.targetHandleOrUrl = targetHandleOrUrl
        self.assignedRepos = assignedRepos
        self.bio = bio
        self.personaPrompt = personaPrompt
        self.dailyPostCap = dailyPostCap
        self.dailyReplyCap = dailyReplyCap
        self.postsSentToday = postsSentToday
        self.repliesSentToday = repliesSentToday
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
        self.counterDay = counterDay
    }
}

/// What the browser extension needs to decide whether it may type a reply for an account.
public struct ReplyBudget: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let platform: SocialPlatform
    public let kind: AccountKind
    public let label: String
    public let repliesSentToday: Int
    public let dailyReplyCap: Int

    public init(id: String, platform: SocialPlatform, kind: AccountKind, label: String, repliesSentToday: Int, dailyReplyCap: Int) {
        self.id = id
        self.platform = platform
        self.kind = kind
        self.label = label
        self.repliesSentToday = repliesSentToday
        self.dailyReplyCap = dailyReplyCap
    }
}

public enum TypedReplyResult: Equatable, Sendable {
    case recorded(remaining: Int)
    case overCap
    case paused(String)
    case unknownAccount
}

public enum PostFormat: String, Codable, CaseIterable, Sendable {
    case breakdown
    case buildInPublic = "build_in_public"
    case tutorial
    case hotTake = "hot_take"
    case oneLiner = "one_liner"
    case question

    public var label: String {
        switch self {
        case .breakdown: return "Breakdown / Thread"
        case .buildInPublic: return "Build in Public"
        case .tutorial: return "Tutorial / List"
        case .hotTake: return "Hot Take"
        case .oneLiner: return "One-Liner"
        case .question: return "Question"
        }
    }

    public var driver: String {
        switch self {
        case .breakdown, .tutorial: return "Bookmarks + Follows"
        case .buildInPublic: return "Follows + Replies"
        case .hotTake, .question: return "Replies"
        case .oneLiner: return "Reposts"
        }
    }
}

public enum StudioAgentId: String, Codable, CaseIterable, Sendable {
    case researcher
    case postMortem = "post_mortem"
    case newsRadar = "news_radar"
    case hookLab = "hook_lab"
    case replyRadar = "reply_radar"
    case analyticsCoach = "analytics_coach"

    public var title: String {
        switch self {
        case .researcher: return "Researcher"
        case .postMortem: return "Post-Mortem"
        case .newsRadar: return "News Radar"
        case .hookLab: return "Hook Lab"
        case .replyRadar: return "Reply Radar"
        case .analyticsCoach: return "Analytics Coach"
        }
    }

    public var scheduleBadge: String {
        switch self {
        case .researcher, .postMortem: return "MORNING"
        case .newsRadar: return "ALL DAY"
        case .hookLab: return "ON DEMAND"
        case .replyRadar: return "LUNCH"
        case .analyticsCoach: return "22:00"
        }
    }

    public var whatItSends: String {
        switch self {
        case .researcher: return "5 posts that took off overnight, and why."
        case .postMortem: return "Yesterday's posts next to my best ones."
        case .newsRadar: return "A ping with the source the moment my niche moves."
        case .hookLab: return "10 hooks for any messy idea."
        case .replyRadar: return "10 fresh posts from accounts 2-10x my size."
        case .analyticsCoach: return "Today's winners, flops and a plan for tomorrow."
        }
    }

    public var actionLine: String {
        switch self {
        case .researcher: return "I pick today's topic."
        case .postMortem: return "I fix one thing today."
        case .newsRadar: return "I post while it's still news."
        case .hookLab: return "I pick one and rewrite it."
        case .replyRadar: return "I reply in my own words."
        case .analyticsCoach: return "I plan tomorrow's posts."
        }
    }
}

public struct AppConfig: Codable, Sendable {
    public var bridgePort: UInt16 = 4789
    /// A Claude family, "haiku" or "sonnet" (older saves hold a versioned ID; only its family counts).
    public var claudeModel: String = "haiku"
    public var discoverySource: String = "both"
    public var minFollowers: Int = 200
    public var maxFollowers: Int = 10000
    public var maxPostAgeHours: Int = 12
    public var authorCooldownHours: Int = 48
    public var interTrackGapMinutes: Int = 3
    public var handshakeEnabled: Bool = true
    public var mentionsEnabled: Bool = true
    public var followBackEnabled: Bool = true
    public var followerSyncEnabled: Bool = true
    public var linkedinApprovalOnly: Bool = true
    public var morningWindowStart: String = "09:30"
    public var morningWindowEnd: String = "11:30"
    public var eveningWindowStart: String = "19:00"
    public var eveningWindowEnd: String = "21:00"
    public var dryRun: Bool = true
    public var debugMode: Bool = false
    public var monthlyBudgetUsd: Double = 10.0
    public var manualNotes: String = ""
    public var workFolderBookmark: Data?
    public var claudeFolderBookmark: Data?
    public var antigravityFolderBookmark: Data?
    /// The day (yyyy-M-d) the X check-in was last decided (scheduled or skipped) through Zernio.
    public var checkInDay: String?
    /// Days a check-in was scheduled, for the 4–5 days a week cadence (last 7 kept).
    public var checkInDays: [String]?
    /// Post images experiment (LinkedIn drafts on Write). Off unless turned on in Settings.
    public var postImagesExperiment: Bool?
    /// Photos of the owner's face for "Comic with me" images, on any LinkedIn account (file names in
    /// the faces folder, on this Mac only).
    public var ownerPhotos: [String]?
    /// The approved cartoon of the owner (file in the faces folder). Once set, every comic is drawn from
    /// it, so the character looks the same in every post.
    public var comicCharacter: String?

    public init() {}
}

public struct RepoSummary: Codable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let recentCommits: [String]
    public let techStack: [String]
    /// The project the checkout belongs to (a worktree's main repo). Nil in older saved data.
    public let project: String?

    public init(name: String, recentCommits: [String], techStack: [String], project: String? = nil) {
        self.name = name
        self.recentCommits = recentCommits
        self.techStack = techStack
        self.project = project
    }

    /// True when an account's chosen names include this repo's project or its own name.
    public func matches(_ chosen: Set<String>) -> Bool {
        chosen.contains(name.lowercased()) || chosen.contains((project ?? name).lowercased())
    }
}

/// One project in the work folder, for choosing which projects an account talks about.
public struct RepoProject: Codable, Sendable, Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let lastActive: Date?
    public let worktrees: Int

    public init(name: String, lastActive: Date?, worktrees: Int) {
        self.name = name
        self.lastActive = lastActive
        self.worktrees = worktrees
    }
}

/// The projects found by the last scan of the work folder. Rescanned once a day.
public struct RepoCatalog: Codable, Sendable, Equatable {
    public var scannedAt: Date?
    public var projects: [RepoProject]

    public init(scannedAt: Date? = nil, projects: [RepoProject] = []) {
        self.scannedAt = scannedAt
        self.projects = projects
    }
}

public struct BridgeContext: Codable, Sendable {
    public let repos: [RepoSummary]
    public let claudeHighlights: [String]
    public let generatedAt: Int64

    public init(repos: [RepoSummary], claudeHighlights: [String], generatedAt: Int64) {
        self.repos = repos
        self.claudeHighlights = claudeHighlights
        self.generatedAt = generatedAt
    }
}

public struct QueuedPostDraft: Codable, Sendable, Identifiable {
    public let id: String
    public let createdAt: Date
    public var accountId: String
    public var accountLabel: String
    public var platform: SocialPlatform
    public var targetUrl: String?
    public var format: PostFormat
    public var title: String
    public var postText: String
    public var sourceSummary: String
    public var scheduledFor: Date?
    /// The owner approved it. An approved X draft is sent to the extension at `scheduledFor`.
    public var approved: Bool?
    /// Made by the daily drafter rather than by hand in Write.
    public var autoDrafted: Bool?
    /// Set once Approve has scheduled it on Zernio. Such a draft is never also sent to Chrome.
    public var zernioPostId: String?
    /// Post image (experiment): the PNG's file name in the images folder, and how it was made.
    public var imageFile: String?
    public var imageStyle: PostImageStyle?
    /// The line on a quote card, and the picture idea for an illustration (kept for ↻ and the analysis).
    public var imageQuote: String?
    public var imageIdea: String?
    /// The picture fal drew, before the Mac added text (a comic can become the owner's character).
    public var imageRawFile: String?
    /// The comic's reaction (ComicReaction raw value), so the next comic picks a different one.
    public var imageReaction: String?
    /// The comic's outfit when the line speaks as someone else (kept so a remake dresses them the same).
    public var imageOutfit: String?
    /// Every image made for this draft, oldest first, so a better earlier one can be used again
    /// (the current one is among them). Nil on drafts from before versions: just the current image.
    public var imageVersions: [ImageVersion]?
    /// A long-form article drafted with this post; the post text is then its teaser.
    public var article: ArticleDraft?

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        accountId: String = "",
        accountLabel: String = "",
        platform: SocialPlatform,
        targetUrl: String? = nil,
        format: PostFormat,
        title: String,
        postText: String,
        sourceSummary: String,
        scheduledFor: Date? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.accountId = accountId
        self.accountLabel = accountLabel.isEmpty ? platform.label : accountLabel
        self.platform = platform
        self.targetUrl = targetUrl
        self.format = format
        self.title = title
        self.postText = postText
        self.sourceSummary = sourceSummary
        self.scheduledFor = scheduledFor
    }
}

public enum ExtensionJobAction: String, Codable, Sendable {
    case publishPost = "PUBLISH_POST"
    case publishReply = "PUBLISH_REPLY"
    case scanFeed = "SCAN_FEED"
    case syncBookmarks = "SYNC_BOOKMARKS"
}

public enum ExtensionJobStatus: String, Codable, Sendable {
    /// Waiting on Zernio to publish at its time. Never handed to the extension.
    case scheduled
    case pending
    case dispatched
    case completed
    case failed
}

public struct ExtensionJob: Codable, Sendable, Identifiable {
    public let id: String
    public let createdAt: Date
    public let accountId: String
    public let accountLabel: String
    public let platform: SocialPlatform
    public let action: ExtensionJobAction
    public let text: String
    public let targetUrl: String?
    /// Settable so a Retry runs in the mode that is current when the owner clicks it.
    public var dryRun: Bool
    public var status: ExtensionJobStatus
    public var resultMessage: String?
    /// When the status last changed. Nil on jobs saved before this field existed.
    public var updatedAt: Date?
    /// Set when the post goes out through Zernio rather than the Chrome extension.
    public var zernioPostId: String?
    /// When Zernio publishes it.
    public var scheduledFor: Date?
    /// The published post on X.
    public var postUrl: String?
    /// The image style that went out with it (post images experiment), for comparing results later.
    public var imageStyle: PostImageStyle?

    public var viaZernio: Bool { zernioPostId != nil }

    public init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        accountId: String = "",
        accountLabel: String = "",
        platform: SocialPlatform,
        action: ExtensionJobAction,
        text: String,
        targetUrl: String? = nil,
        dryRun: Bool = true,
        status: ExtensionJobStatus = .pending,
        resultMessage: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.accountId = accountId
        self.accountLabel = accountLabel.isEmpty ? platform.label : accountLabel
        self.platform = platform
        self.action = action
        self.text = text
        self.targetUrl = targetUrl
        self.dryRun = dryRun
        self.status = status
        self.resultMessage = resultMessage
    }
}

public struct ApiUsageSummary: Codable, Sendable {
    public var date: String
    public var anthropicInputTokensToday: Int = 0
    public var anthropicOutputTokensToday: Int = 0
    public var anthropicUsdToday: Double = 0
    public var anthropicUsd30d: Double = 0
    public var jevEvalsToday: Int = 0
    public var jevUsdToday: Double = 0
    public var jevUsd30d: Double = 0
    /// fal.ai image spend (post images experiment). Optional so older files still load.
    public var falUsdToday: Double?
    public var falUsd30d: Double?

    public var totalUsdToday: Double { anthropicUsdToday + jevUsdToday + (falUsdToday ?? 0) }
    public var totalUsd30d: Double { anthropicUsd30d + jevUsd30d + (falUsd30d ?? 0) }

    public init(date: String = "") {
        self.date = date
    }
}

public enum DebugLogLevel: String, Codable, CaseIterable, Sendable {
    case error = "ERROR"
    case warn = "WARN"
    case info = "INFO"
    case debug = "DEBUG"
}

public struct DebugLogEntry: Codable, Sendable, Identifiable {
    public let id: String
    public let timestamp: Date
    public let level: DebugLogLevel
    public let source: String
    public let message: String

    public init(
        id: String = UUID().uuidString,
        timestamp: Date = Date(),
        level: DebugLogLevel,
        source: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.source = source
        self.message = message
    }
}

public struct GrowthMetricEntry: Codable, Sendable, Identifiable {
    public let id: String
    public let date: String
    public let accountId: String
    public let followers: Int
    public let newFollowers: Int
    public let unfollowers: Int
    public let impressions: Int
    public let bookmarks: Int
    public let format: PostFormat?

    public init(
        id: String = UUID().uuidString,
        date: String,
        accountId: String,
        followers: Int,
        newFollowers: Int,
        unfollowers: Int,
        impressions: Int,
        bookmarks: Int,
        format: PostFormat? = nil
    ) {
        self.id = id
        self.date = date
        self.accountId = accountId
        self.followers = followers
        self.newFollowers = newFollowers
        self.unfollowers = unfollowers
        self.impressions = impressions
        self.bookmarks = bookmarks
        self.format = format
    }
}
