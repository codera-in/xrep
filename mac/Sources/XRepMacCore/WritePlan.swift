import Foundation

/// Where a plan's angles come from: one Studio agent, or a mix of them.
public enum AngleSource: String, Codable, CaseIterable, Sendable {
    case hookLab = "hook_lab"
    case researcher
    case newsRadar = "news_radar"
    case postMortem = "post_mortem"
    case analyticsCoach = "analytics_coach"
    case mix

    public var label: String {
        switch self {
        case .hookLab: return "Hook Lab"
        case .researcher: return "Researcher"
        case .newsRadar: return "News Radar"
        case .postMortem: return "Post-Mortem"
        case .analyticsCoach: return "Analytics Coach"
        case .mix: return "Mix"
        }
    }

    /// The agent briefs this source asks Claude to follow.
    var briefs: [String] {
        switch self {
        case .hookLab: return [AgentIdeas.brief(for: .hookLab)]
        case .researcher: return [AgentIdeas.brief(for: .researcher)]
        case .newsRadar: return [AgentIdeas.brief(for: .newsRadar)]
        case .postMortem: return [AgentIdeas.brief(for: .postMortem)]
        case .analyticsCoach: return [AgentIdeas.brief(for: .analyticsCoach)]
        case .mix: return [.hookLab, .researcher, .newsRadar, .analyticsCoach].map { AgentIdeas.brief(for: $0) }
        }
    }
}

/// One post in the plan: a date, an angle and a style, then the draft written from it.
public struct PlanRow: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var accountId: String
    /// Nil for a single post: its time is set on the row.
    public var date: Date?
    public var style: PostFormat
    public var angle: String
    /// The draft in Review & Send written from this row.
    public var draftId: String?
    /// Set once the draft is scheduled on Zernio (the draft leaves the list after it posts).
    public var zernioPostId: String?
    /// The text as scheduled, so the card still shows it after the draft leaves Review & Send.
    public var scheduledText: String?
    /// Facts the owner confirmed in "Interview me"; the draft may use only these as facts.
    public var facts: [String]?
    /// An article row: its draft carries the article, and its post text is the teaser.
    public var isArticle: Bool?

    public init(id: String = UUID().uuidString, accountId: String, date: Date?, style: PostFormat, angle: String) {
        self.id = id
        self.accountId = accountId
        self.date = date
        self.style = style
        self.angle = angle
    }
}

/// The Write screen's plan: the topic, who posts, how many, and one row per post.
public struct WritePlan: Codable, Sendable, Equatable {
    public var topic: String = ""
    public var accountIds: [String] = []
    /// 1 = a single post; otherwise this many days ahead.
    public var days: Int = 7
    public var times: [String] = []
    public var source: AngleSource = .hookLab
    /// Nil = each angle picks its own style (Mixed).
    public var style: PostFormat?
    public var rows: [PlanRow] = []
    /// What the last finished plan scheduled ("Fri, Dec 18 · 9:30 AM · LinkedIn · Personal"), shown
    /// on the fresh Write screen until the next plan starts.
    public var justScheduled: [String]?
    /// An "Interview me" run in progress; cleared once its angles are made.
    public var interview: PlanInterview?
    /// Set when Style is Article: the article's criteria. Nil for ordinary posts.
    public var article: ArticleCriteria?

    public init() {}
}

/// Where a plan stands, for the step strip and the one primary button.
public enum PlanStage: Int, Sendable {
    case plan = 1, angles, drafts, schedule, done
}

/// Writes the angles for one account's plan. Defaults to Claude; tests put a fake here.
public typealias AngleWriter = @MainActor (_ account: SocialAccountProfile, _ plan: WritePlan, _ count: Int, _ avoid: [String], _ store: AppStateStore) async throws -> [(angle: String, style: PostFormat)]

/// Writes one plan post from the topic and its angle (never from repo work). Tests put a fake here.
public typealias PlanPostWriter = @MainActor (_ account: SocialAccountProfile, _ style: PostFormat, _ idea: String, _ avoid: [String], _ store: AppStateStore) async throws -> (title: String, postText: String)

extension AppStateStore {
    public func savePlan() { saveJSON(plan, to: "plan.json") }

    public func planStage() -> PlanStage {
        if plan.rows.isEmpty { return .plan }
        if plan.rows.contains(where: { $0.draftId == nil }) { return .angles }
        if plan.rows.contains(where: { rowStatus($0) == .draft }) { return .schedule }
        return .done
    }

    public enum RowStatus: Sendable { case angle, draft, scheduled, gone }

    public func rowStatus(_ row: PlanRow) -> RowStatus {
        if row.zernioPostId != nil { return .scheduled }
        guard let id = row.draftId else { return .angle }
        guard let draft = drafts.first(where: { $0.id == id }) else { return .gone }
        return draft.zernioPostId != nil ? .scheduled : .draft
    }

    /// The dates for each ticked account: free slots from its post times (or the plan's times).
    func planDates(for accountId: String) -> [Date?] {
        guard plan.days > 1 else { return [nextFreeSlot(accountId: accountId, times: plan.times.isEmpty ? nil : plan.times)] }
        let times = plan.times.isEmpty ? nil : plan.times
        let perDay = max(1, (times ?? accounts.first { $0.id == accountId }?.draftTimes ?? ["09:30"]).count)
        return planSlots(accountId: accountId, count: plan.days * perDay, times: times).map { Optional($0) }
    }

    /// Step 1 → 2: one angle per date, per ticked account.
    public func suggestAngles() async {
        let targets = accounts.filter { plan.accountIds.contains($0.id) }
        guard !targets.isEmpty else { statusMessage = "Tick at least one account."; return }
        plan.justScheduled = nil  // the next plan has started
        var rows: [PlanRow] = []
        for acc in targets {
            let dates = planDates(for: acc.id)
            do {
                statusMessage = "Suggesting \(dates.count) angles for \(acc.label)..."
                let angles = try await angleWriter(acc, plan, dates.count, [], self)
                for (i, date) in dates.enumerated() where i < angles.count {
                    rows.append(PlanRow(accountId: acc.id, date: date, style: plan.style ?? angles[i].style, angle: angles[i].angle))
                }
            } catch {
                log(level: .error, source: acc.label, message: "Angles failed: \(error.localizedDescription)")
                statusMessage = error.localizedDescription
            }
        }
        plan.rows = rows.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        savePlan()
        if !rows.isEmpty { statusMessage = "\(rows.count) angles ready. Edit them, then Write drafts." }
    }

    /// Replaces one row's angle with a new one that differs from the rest.
    public func redoAngle(_ rowId: String) async {
        guard let idx = plan.rows.firstIndex(where: { $0.id == rowId }),
              let acc = accounts.first(where: { $0.id == plan.rows[idx].accountId }) else { return }
        let others = plan.rows.filter { $0.id != rowId }.map(\.angle)
        do {
            if let fresh = try await angleWriter(acc, plan, 1, others, self).first,
               let i = plan.rows.firstIndex(where: { $0.id == rowId }) {
                plan.rows[i].angle = fresh.angle
                if plan.style == nil { plan.rows[i].style = fresh.style }
                savePlan()
            }
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    /// Step 2 → 3: writes a draft for every row that has none, dated from the row.
    public func writePlanDrafts() async {
        var written = 0
        for row in plan.rows where row.draftId == nil {
            guard let acc = accounts.first(where: { $0.id == row.accountId }) else { continue }
            if row.isArticle == true {
                if await writeArticleRow(row.id, sources: nil, fixing: []) { written += 1 }
                continue
            }
            statusMessage = "Writing \(written + 1) of \(plan.rows.filter { $0.draftId == nil }.count + written)..."
            let idea = "\(plan.topic)\n\nThis post's angle: \(row.angle)" + Self.factsRule(row.facts ?? [])
            let others = plan.rows.filter { $0.id != row.id && $0.accountId == row.accountId }.map(\.angle)
            do {
                let res = try await planPostWriter(acc, row.style, idea, others, self)
                let draft = QueuedPostDraft(
                    accountId: acc.id, accountLabel: acc.label, platform: acc.platform,
                    targetUrl: (acc.platform == .linkedin && acc.kind == .companyPage) ? acc.targetHandleOrUrl : nil,
                    format: row.style, title: res.title, postText: res.postText, sourceSummary: "Plan",
                    scheduledFor: row.date
                )
                drafts.append(draft)
                saveDrafts()
                if let i = plan.rows.firstIndex(where: { $0.id == row.id }) { plan.rows[i].draftId = draft.id }
                savePlan()
                written += 1
            } catch {
                log(level: .error, source: acc.label, message: "Draft failed: \(error.localizedDescription)")
                statusMessage = error.localizedDescription
            }
        }
        if written > 0 { statusMessage = "\(written) drafts written. Read them, then Schedule all." }
    }

    /// Step 3 → 4: schedules every written, unscheduled row on Zernio at its date.
    public func schedulePlan() async {
        var done = 0
        for row in plan.rows where rowStatus(row) == .draft {
            guard let id = row.draftId else { continue }
            if let i = drafts.firstIndex(where: { $0.id == id }), drafts[i].scheduledFor == nil {
                drafts[i].scheduledFor = nextFreeSlot(accountId: row.accountId)
            }
            await approve(id)
            if let draft = drafts.first(where: { $0.id == id }), let postId = draft.zernioPostId,
               let i = plan.rows.firstIndex(where: { $0.id == row.id }) {
                plan.rows[i].zernioPostId = postId
                plan.rows[i].scheduledText = draft.postText
                plan.rows[i].date = draft.scheduledFor ?? plan.rows[i].date
                done += 1
            }
        }
        savePlan()
        statusMessage = "Scheduled \(done) on Zernio"
        finishPlanIfAllScheduled()
    }

    /// The rows still on the Write board: a scheduled post lives in Review & Send → Scheduled.
    public var openPlanRows: [PlanRow] { plan.rows.filter { rowStatus($0) != .scheduled } }

    /// Once every post in the plan is scheduled, Write starts over at step 1: the topic is cleared,
    /// who posts / how many / source / style are kept, and a note says what was scheduled.
    /// Returns true when it reset the plan.
    @discardableResult
    public func finishPlanIfAllScheduled() -> Bool {
        guard !plan.rows.isEmpty, plan.rows.allSatisfy({ rowStatus($0) == .scheduled }) else { return false }
        plan.justScheduled = plan.rows.map { row in
            let when = rowDate(row).map { $0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()) } ?? "as soon as possible"
            let who = accounts.first { $0.id == row.accountId }?.label ?? "account"
            return "\(when) · \(who)"
        }
        plan.rows = []
        plan.topic = ""
        savePlan()
        return true
    }

    /// The row's real time: its draft's slot once written, else the row's own.
    public func rowDate(_ row: PlanRow) -> Date? {
        row.draftId.flatMap { id in drafts.first { $0.id == id }?.scheduledFor } ?? row.date
    }

    /// The post text for the card: the draft while it exists, else the text as scheduled.
    public func rowText(_ row: PlanRow) -> String? {
        row.draftId.flatMap { id in drafts.first { $0.id == id }?.postText } ?? row.scheduledText
    }

    /// Changes a row's time. A scheduled post is moved on Zernio first; the row changes only if that works.
    public func setRowTime(_ rowId: String, _ date: Date) async {
        guard let i = plan.rows.firstIndex(where: { $0.id == rowId }) else { return }
        let row = plan.rows[i]
        if rowStatus(row) == .scheduled {
            guard let draftId = row.draftId, drafts.contains(where: { $0.id == draftId }) else {
                statusMessage = "This post already left Review & Send; move it in Zernio."
                return
            }
            guard await moveScheduled(draftId, to: date) else { return }
        } else if let draftId = row.draftId, let d = drafts.firstIndex(where: { $0.id == draftId }) {
            drafts[d].scheduledFor = date
            saveDrafts()
        }
        if let j = plan.rows.firstIndex(where: { $0.id == rowId }) { plan.rows[j].date = date }
        savePlan()
    }

    /// Takes a scheduled post off Zernio; the card goes back to an editable draft.
    public func unscheduleRow(_ rowId: String) async {
        guard let row = plan.rows.first(where: { $0.id == rowId }), let draftId = row.draftId else { return }
        await undoApprove(draftId)
        guard drafts.first(where: { $0.id == draftId })?.zernioPostId == nil,
              let i = plan.rows.firstIndex(where: { $0.id == rowId }) else { return }
        plan.rows[i].zernioPostId = nil
        plan.rows[i].scheduledText = nil
        savePlan()
    }

    /// Writes a fresh draft for one row from its angle, replacing the old draft.
    public func rewriteRow(_ rowId: String) async {
        guard let i = plan.rows.firstIndex(where: { $0.id == rowId }), rowStatus(plan.rows[i]) != .scheduled else { return }
        plan.rows[i].date = rowDate(plan.rows[i])
        if let old = plan.rows[i].draftId { drafts.removeAll { $0.id == old }; saveDrafts() }
        plan.rows[i].draftId = nil
        let keep = plan.rows
        plan.rows = keep.filter { $0.id == rowId }
        await writePlanDrafts()
        let written = plan.rows.first
        plan.rows = keep.map { $0.id == rowId ? (written ?? $0) : $0 }
        savePlan()
    }

    /// Empties the topic (and any interview on it) to start fresh. Accounts, style and criteria stay.
    public func clearTopic() {
        plan.topic = ""
        plan.interview = nil
        savePlan()
    }

    public func clearPlan() {
        plan.rows = []
        plan.justScheduled = nil
        savePlan()
    }

    /// Claude writes `count` angles for the account, following the chosen agent(s).
    public static let claudeAngleWriter: AngleWriter = { account, plan, count, avoid, store in
        let res = try await ClaudeService.generateAngles(
            apiKey: store.secrets.value("anthropicApiKey"),
            model: store.config.claudeModel,
            account: account,
            topic: plan.topic,
            count: count,
            briefs: plan.source.briefs,
            fixedStyle: plan.style,
            avoid: avoid
        )
        store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
        return res.angles
    }

    public static let claudePlanPostWriter: PlanPostWriter = { account, style, idea, avoid, store in
        let res = try await ClaudeService.generateAccountPost(
            apiKey: store.secrets.value("anthropicApiKey"),
            model: store.config.claudeModel,
            account: account,
            format: style,
            context: AppStateStore.topicOnlyContext(for: account),
            idea: idea,
            avoid: avoid
        )
        store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
        return (res.title, res.postText)
    }
}
