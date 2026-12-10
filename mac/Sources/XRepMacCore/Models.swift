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
        nextRunAt: Date? = nil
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
    }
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
    public var claudeModel: String = "claude-haiku-4-5"
    public var discoverySource: String = "both"
    public var minFollowers: Int = 200
    public var maxFollowers: Int = 25000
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

    public init() {}
}

public struct RepoSummary: Codable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let recentCommits: [String]
    public let techStack: [String]

    public init(name: String, recentCommits: [String], techStack: [String]) {
        self.name = name
        self.recentCommits = recentCommits
        self.techStack = techStack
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
}

public enum ExtensionJobStatus: String, Codable, Sendable {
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
    public let dryRun: Bool
    public var status: ExtensionJobStatus
    public var resultMessage: String?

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

    public var totalUsdToday: Double { anthropicUsdToday + jevUsdToday }
    public var totalUsd30d: Double { anthropicUsd30d + jevUsd30d }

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
