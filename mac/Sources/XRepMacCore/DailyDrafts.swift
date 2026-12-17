import Foundation

public enum DailyDraftError: LocalizedError {
    case noKey
    public var errorDescription: String? {
        "No Anthropic key saved. Add one in Settings → Keys & folders, then click Draft more now."
    }
}

/// Writes one post for an account: (account, format, context, avoid-titles) → title and text.
extension AppStateStore {
    /// Fixes drafts whose text is Claude's raw JSON (saved before the forgiving parser): the post
    /// becomes the postText inside it. Scheduled drafts are left alone. Returns how many were fixed.
    @discardableResult
    public func repairJSONDrafts() -> Int {
        var fixed = 0
        for i in drafts.indices where drafts[i].zernioPostId == nil {
            var text = drafts[i].postText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("{"), text.contains("\"postText\""), let parsed = ClaudeService.parsePostJSON(text) {
                text = parsed.postText
            }
            // Markdown shows as literal ** on LinkedIn and X (Dec 17 2026).
            let plain = ClaudeService.plainPostText(text)
            guard plain != drafts[i].postText.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            drafts[i].postText = plain
            fixed += 1
        }
        if fixed > 0 {
            saveDrafts()
            log(level: .info, source: "drafts", message: "Repaired \(fixed) draft(s): raw JSON or markdown symbols.")
        }
        return fixed
    }
}

public typealias DraftWriter = @MainActor (SocialAccountProfile, PostFormat, String, [String], AppStateStore) async throws -> (title: String, postText: String)

/// Daily drafts: every morning XRep drafts each account's posts for the day from that account's
/// projects and the owner's sessions. The owner edits and approves them in Review & Send.
/// Nothing is posted without Approve.
extension AppStateStore {
    /// Drafts are made from this hour on, or when the Mac wakes after it.
    public static let dailyDraftHour = 8

    public static let claudeDraftWriter: DraftWriter = { account, format, context, avoid, store in
        guard store.hasSecret("anthropicApiKey") else { throw DailyDraftError.noKey }
        let avoidNote = avoid.isEmpty ? "" : "\n\nDo not repeat these recent posts:\n" + avoid.map { "- \($0)" }.joined(separator: "\n")
        let res = try await ClaudeService.generateAccountPost(
            apiKey: store.secrets.value("anthropicApiKey"),
            model: store.config.claudeModel,
            account: account,
            format: format,
            context: context + avoidNote
        )
        store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
        return (res.title, res.postText)
    }

    /// The format for the i-th draft of the day: a technical breakdown in the morning, a build log later.
    static func dailyFormat(_ index: Int, platform: SocialPlatform) -> PostFormat {
        if platform == .linkedin { return .buildInPublic }
        return [PostFormat.breakdown, .buildInPublic, .hotTake][index % 3]
    }

    /// Today's post times for an account, one per draft, up to its posts-per-day cap.
    public static func todaysSlots(for account: SocialAccountProfile, now: Date, calendar: Calendar = .current) -> [Date] {
        let startOfDay = calendar.startOfDay(for: now)
        return account.draftTimes
            .compactMap(SocialAccountProfile.minutes(of:))
            .sorted()
            .prefix(max(0, account.dailyPostCap))
            .compactMap { calendar.date(byAdding: .minute, value: $0, to: startOfDay) }
    }

    /// Accounts whose drafts for today are due: daily drafts on, after 08:00, not made yet today.
    public func accountsDueForDailyDrafts(now: Date = Date(), calendar: Calendar = .current) -> [String] {
        guard calendar.component(.hour, from: now) >= Self.dailyDraftHour else { return [] }
        let today = Self.dayKey(now, calendar)
        return accounts.filter { $0.autoDraftOn && $0.lastAutoDraftDay != today }.map(\.id)
    }

    /// Called by the scheduler. Starts the day's drafts when due. Never waits.
    public func runDailyDraftsIfDue(now: Date = Date()) {
        guard !dailyDrafting, !accountsDueForDailyDrafts(now: now).isEmpty else { return }
        Task { await makeDailyDrafts(now: now) }
    }

    /// Makes the day's drafts. `force` ("Draft more now") drafts every account with daily drafts on,
    /// even when today's are already made. Returns how many drafts were added.
    @discardableResult
    public func makeDailyDrafts(now: Date = Date(), force: Bool = false, calendar: Calendar = .current) async -> Int {
        guard !dailyDrafting else { return 0 }
        dailyDrafting = true
        defer { dailyDrafting = false }

        let ids = force ? accounts.filter(\.autoDraftOn).map(\.id) : accountsDueForDailyDrafts(now: now, calendar: calendar)
        guard !ids.isEmpty else { return 0 }

        // Mark the day first, so a slow or failed run is never repeated every 15 seconds.
        let today = Self.dayKey(now, calendar)
        for id in ids {
            if let i = accounts.firstIndex(where: { $0.id == id }) { accounts[i].lastAutoDraftDay = today }
        }
        saveAccounts()

        var made = 0
        for id in ids {
            guard let account = accounts.first(where: { $0.id == id }) else { continue }
            let slots = Self.todaysSlots(for: account, now: now, calendar: calendar)
            let (context, source) = await composeContextStringAsync(for: account)
            for (index, slot) in slots.enumerated() {
                if await addDraft(for: account, format: Self.dailyFormat(index, platform: account.platform),
                                  context: context, source: source, postAt: slot > now ? slot : nil) {
                    made += 1
                }
            }
        }
        if made > 0 {
            statusMessage = "\(made) draft\(made == 1 ? "" : "s") ready in Review & Send"
            log(level: .info, source: "daily drafts", message: "Made \(made) drafts for today.")
            notifyInfo?("XRep drafts are ready", "\(made) post\(made == 1 ? "" : "s") to review in XRep Studio.")
        }
        return made
    }

    /// Writes a fresh version of a draft in place, keeping its account and time.
    public func redraft(_ draftId: String) async {
        guard let idx = drafts.firstIndex(where: { $0.id == draftId }),
              let account = accounts.first(where: { $0.id == drafts[idx].accountId }) else { return }
        let old = drafts[idx]
        let (context, _) = await composeContextStringAsync(for: account)
        do {
            let res = try await draftWriter(account, old.format, context, [old.title], self)
            guard let i = drafts.firstIndex(where: { $0.id == draftId }) else { return }
            drafts[i].title = res.title
            drafts[i].postText = res.postText
            drafts[i].approved = nil
            saveDrafts()
            statusMessage = "Redrafted '\(res.title)'"
        } catch {
            log(level: .error, source: account.label, message: "Redraft failed: \(error.localizedDescription)")
            statusMessage = error.localizedDescription
        }
    }

    /// Approves an X draft: it posts at its time, or now when no time is left today.
    public func approveDraft(_ draftId: String, now: Date = Date()) {
        guard let idx = drafts.firstIndex(where: { $0.id == draftId }), drafts[idx].platform == .x else { return }
        drafts[idx].approved = true
        saveDrafts()
        let draft = drafts[idx]
        if let at = draft.scheduledFor, at > now {
            statusMessage = "Approved. Posts at \(at.formatted(date: .omitted, time: .shortened))."
        } else {
            enqueueBrowserPost(from: draft)
        }
    }

    public func unapproveDraft(_ draftId: String) {
        guard let idx = drafts.firstIndex(where: { $0.id == draftId }) else { return }
        drafts[idx].approved = nil
        saveDrafts()
    }

    private func addDraft(for account: SocialAccountProfile, format: PostFormat, context: String, source: String, postAt: Date?) async -> Bool {
        let recent = drafts.filter { $0.accountId == account.id }.prefix(6).map(\.title)
        do {
            let res = try await draftWriter(account, format, context, Array(recent), self)
            drafts.append(QueuedPostDraft(
                accountId: account.id,
                accountLabel: account.label,
                platform: account.platform,
                targetUrl: (account.platform == .linkedin && account.kind == .companyPage) ? account.targetHandleOrUrl : nil,
                format: format,
                title: res.title,
                postText: res.postText,
                sourceSummary: source,
                scheduledFor: postAt
            ))
            drafts[drafts.count - 1].autoDrafted = true
            saveDrafts()
            return true
        } catch {
            log(level: .error, source: account.label, message: "Daily draft failed: \(error.localizedDescription)")
            return false
        }
    }
}
