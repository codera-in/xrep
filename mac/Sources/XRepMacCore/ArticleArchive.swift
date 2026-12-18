import Foundation

/// An article saved to the archive under a group (a kind of article, e.g. "DPDP for small business").
public struct ArchivedArticle: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var group: String
    public let savedAt: Date
    public var accountId: String
    public var accountLabel: String
    public var platform: SocialPlatform
    public var topic: String
    public var criteria: ArticleCriteria
    public var article: ArticleDraft
    public var teaser: String

    public init(id: String = UUID().uuidString, group: String, savedAt: Date = Date(), accountId: String, accountLabel: String,
                platform: SocialPlatform, topic: String, criteria: ArticleCriteria, article: ArticleDraft, teaser: String) {
        self.id = id
        self.group = group
        self.savedAt = savedAt
        self.accountId = accountId
        self.accountLabel = accountLabel
        self.platform = platform
        self.topic = topic
        self.criteria = criteria
        self.article = article
        self.teaser = teaser
    }
}

extension AppStateStore {
    static let archiveFile = "article-archive.json"

    public func saveArchive() { saveJSON(articleArchive, to: Self.archiveFile) }

    /// Group names, most recently used first.
    public var archiveGroups: [String] {
        var seen = Set<String>()
        return articleArchive.sorted { $0.savedAt > $1.savedAt }.map(\.group).filter { seen.insert($0.lowercased()).inserted }
    }

    /// The group to offer first: the newest group, else a name from the topic's title line.
    public func suggestedArchiveGroup(topic: String) -> String {
        if let g = archiveGroups.first { return g }
        let title = ArticleService.searchQuery(topic)
        let short = title.split(separator: ":").first.map(String.init) ?? title
        return String(short.trimmingCharacters(in: .whitespaces).prefix(40))
    }

    /// Saves a copy of a draft's article under `group`. The draft itself is left as it is.
    @discardableResult
    public func archiveArticle(draftId: String, group: String) -> Bool {
        guard let d = drafts.first(where: { $0.id == draftId }), let article = d.article else { return false }
        let name = group.trimmingCharacters(in: .whitespacesAndNewlines)
        // An existing group with the same name in other capitals is reused.
        let groupName = archiveGroups.first { $0.lowercased() == name.lowercased() } ?? (name.isEmpty ? "Articles" : name)
        let item = ArchivedArticle(group: groupName, accountId: d.accountId, accountLabel: d.accountLabel, platform: d.platform,
                                   topic: plan.topic, criteria: plan.article ?? ArticleCriteria(), article: article, teaser: d.postText)
        articleArchive.insert(item, at: 0)
        saveArchive()
        statusMessage = "Saved to the archive under “\(groupName)”."
        return true
    }

    /// Puts an archived article back in Write as an article card at the account's next free time.
    /// No Claude call.
    public func restoreArchived(_ id: String) {
        guard let a = articleArchive.first(where: { $0.id == id }) else { return }
        let acc = accounts.first { $0.id == a.accountId }
        let when = nextFreeSlot(accountId: a.accountId)
        var draft = QueuedPostDraft(
            accountId: a.accountId, accountLabel: acc?.label ?? a.accountLabel, platform: a.platform,
            targetUrl: acc.flatMap { ($0.platform == .linkedin && $0.kind == .companyPage) ? $0.targetHandleOrUrl : nil },
            format: .breakdown, title: a.article.title, postText: a.teaser, sourceSummary: "Article",
            scheduledFor: when
        )
        draft.article = a.article
        drafts.append(draft)
        saveDrafts()
        var row = PlanRow(accountId: a.accountId, date: when, style: .breakdown, angle: "Article: \(a.article.title)")
        row.isArticle = true
        row.draftId = draft.id
        plan.rows.append(row)
        plan.justScheduled = nil
        if plan.accountIds.isEmpty { plan.accountIds = [a.accountId] }
        if plan.article == nil { plan.article = a.criteria }
        if plan.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { plan.topic = a.topic }
        savePlan()
        statusMessage = "Restored “\(a.article.title)” to Write."
    }

    /// Fills Write's setup with the archived article's topic, criteria and account, set to Article.
    /// Only when the plan is empty, so a plan in progress is never overwritten.
    @discardableResult
    public func newArticleLike(_ id: String) -> Bool {
        guard plan.rows.isEmpty, let a = articleArchive.first(where: { $0.id == id }) else { return false }
        plan.topic = a.topic
        plan.article = a.criteria
        if accounts.contains(where: { $0.id == a.accountId }) { plan.accountIds = [a.accountId] }
        plan.interview = nil
        savePlan()
        statusMessage = "Write is set up like “\(a.article.title)”. Change the topic, then Draft article."
        return true
    }

    public func deleteArchived(_ id: String) {
        articleArchive.removeAll { $0.id == id }
        saveArchive()
    }

    public func renameArchiveGroup(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        for i in articleArchive.indices where articleArchive[i].group == old { articleArchive[i].group = name }
        saveArchive()
    }

    /// Archived articles matching `query` (title, topic, group or text), grouped, newest group first.
    public func archiveByGroup(matching query: String) -> [(group: String, items: [ArchivedArticle])] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hits = articleArchive.filter { a in
            q.isEmpty || [a.article.title, a.topic, a.group, a.article.body, a.accountLabel].joined(separator: " ").lowercased().contains(q)
        }
        return archiveGroups.compactMap { g in
            let items = hits.filter { $0.group == g }.sorted { $0.savedAt > $1.savedAt }
            return items.isEmpty ? nil : (g, items)
        }
    }
}
