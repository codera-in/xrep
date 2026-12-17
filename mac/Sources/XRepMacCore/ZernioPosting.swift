import Foundation

/// Approved drafts go out through Zernio: X drafts with the X account's key, personal LinkedIn drafts
/// with a second Zernio account's key. Without the X key, X drafts go through the Chrome extension. Nothing reaches Zernio during XRep Studio's pause after a platform warning.
extension AppStateStore {
    /// The X Zernio account's key (the first key saved, before LinkedIn had its own).
    public static let zernioKeyName = "zernioApiKey"
    /// A second Zernio account, used only for LinkedIn.
    public static let zernioLinkedInKeyName = "zernioLinkedInApiKey"

    public static func zernioKeyName(for platform: SocialPlatform) -> String {
        platform == .x ? zernioKeyName : zernioLinkedInKeyName
    }
    /// How often XRep asks Zernio whether scheduled posts went out.
    public static let zernioCheckEvery: TimeInterval = 60
    /// Zernio error categories that mean X is pushing back on the account: they pause XRep like a rate limit.
    static let zernioWarningCategories: Set<String> = ["user_abuse", "platform_rate_limit"]

    /// The Zernio client for `platform`'s account, or nil when its key is not saved.
    public func zernioClient(_ platform: SocialPlatform = .x) -> ZernioClient? {
        let key = secrets.value(Self.zernioKeyName(for: platform)).trimmingCharacters(in: .whitespacesAndNewlines)
        // Each Zernio result reaches the store directly, so a rejected key or no balance shows a warning.
        let observer: ZernioClient.Observer = { [weak self] label, status, message in
            Task { @MainActor in self?.noteService(label, status: status, message: message) }
        }
        return key.isEmpty ? nil : ZernioClient(apiKey: key, transport: zernioTransport, label: "Zernio \(platform.label)", observer: observer)
    }

    /// Checks `platform`'s key and returns "Connected · X @imsedhu" or "Connected · LinkedIn Sedhuraja Nallayan".
    public func testZernio(_ platform: SocialPlatform = .x) async -> String {
        guard let client = zernioClient(platform) else { return "No \(platform.label) Zernio key saved. Save a key first." }
        do {
            guard let acc = try await client.account(platform) else {
                return "The key works, but no \(platform.label) account is connected in that Zernio account."
            }
            // The balance is extra: a workspace not on balance billing (or an older API) just leaves it out.
            let amount: Double? = (try? await client.balance()) ?? nil
            let money = amount.map { " · Balance \(KeyChecks.usd($0))" } ?? ""
            if platform == .x {
                zernioAccountId = acc.id
                return "Connected · X \(acc.username.hasPrefix("@") ? acc.username : "@\(acc.username)")" + money
            }
            zernioLinkedInAccountId = acc.id
            // Every connection and every company page it can post as.
            let names = try await client.accounts(.linkedin).map(\.name)
            return "Connected · LinkedIn " + names.joined(separator: " · ") + money
        } catch {
            return "Zernio test failed: \(error.localizedDescription)"
        }
    }

    /// True when Approve sends this draft through Zernio: that platform's key is saved, the mode is Live,
    /// and the draft is an X post or a personal LinkedIn post. Company page drafts stay Copy & Open.
    public func postsViaZernio(_ draft: QueuedPostDraft) -> Bool {
        zernioBlocker(draft) == nil
    }

    /// Why this draft cannot be scheduled on Zernio, or nil when it can. A company page must be linked
    /// to its own Zernio account; a personal account may use the platform's first connected account.
    public func zernioBlocker(_ draft: QueuedPostDraft) -> String? {
        guard zernioClient(draft.platform) != nil else {
            return "Save the \(draft.platform.label) Zernio key in Settings → Keys & folders."
        }
        if isDryRun { return "Dry Run is on. Switch to Live to schedule on Zernio." }
        let account = accounts.first { $0.id == draft.accountId }
        if account?.zernioAccountId == nil && account?.kind == .companyPage {
            return "\(account?.label ?? draft.accountLabel) is not linked to Zernio. Link it in Settings → Accounts."
        }
        return nil
    }

    /// The account's current name: drafts keep the name from when they were written.
    public func currentLabel(_ draft: QueuedPostDraft) -> String {
        accounts.first { $0.id == draft.accountId }?.label ?? draft.accountLabel
    }

    /// The accounts connected in `platform`'s Zernio account, for the Settings → Accounts picker.
    public func zernioAccounts(_ platform: SocialPlatform) async throws -> [ZernioAccount] {
        guard let client = zernioClient(platform) else { throw ZernioError.http(0, "Save the \(platform.label) Zernio key first.") }
        return try await client.accounts(platform)
    }

    /// The next time from the account's post times that is after `after` and not already taken by
    /// another draft or scheduled post of the same account.
    public func nextFreeSlot(accountId: String, after: Date = Date(), times: [String]? = nil) -> Date {
        planSlots(accountId: accountId, count: 1, times: times, from: after).first ?? after
    }

    /// `count` free times for the account, from `from` onward, using `times` (or the account's post times).
    public func planSlots(accountId: String, count: Int, times: [String]? = nil, from: Date = Date()) -> [Date] {
        let account = accounts.first { $0.id == accountId }
        let dayTimes = (times ?? account?.draftTimes ?? ["09:30"]).compactMap(SocialAccountProfile.minutes(of:)).sorted()
        guard count > 0, !dayTimes.isEmpty else { return [] }
        let cal = Calendar.current
        let taken = Set(
            drafts.filter { $0.accountId == accountId }.compactMap(\.scheduledFor).map { Int($0.timeIntervalSince1970 / 60) }
            + jobs.filter { $0.accountId == accountId && ($0.status == .scheduled || $0.status == .pending) }
                .compactMap(\.scheduledFor).map { Int($0.timeIntervalSince1970 / 60) }
        )
        var slots: [Date] = []
        let startDay = cal.startOfDay(for: from)
        for dayOffset in 0..<(count + 400) {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: startDay) else { break }
            for minutes in dayTimes {
                guard let at = cal.date(byAdding: .minute, value: minutes, to: day), at > from else { continue }
                if taken.contains(Int(at.timeIntervalSince1970 / 60)) { continue }
                slots.append(at)
                if slots.count == count { return slots }
            }
        }
        return slots
    }

    /// Schedules every draft that has a time and can go through Zernio. Returns how many were scheduled.
    @discardableResult
    public func scheduleAll(now: Date = Date()) async -> Int {
        let ready = drafts.filter { $0.approved != true && $0.scheduledFor != nil && postsViaZernio($0) }.map(\.id)
        scheduling.formUnion(ready)  // every card it will send shows the spinner from the start
        defer { scheduling.subtract(ready) }
        var done = 0
        for id in ready {
            await approve(id, now: now)
            if drafts.first(where: { $0.id == id })?.zernioPostId != nil { done += 1 }
        }
        statusMessage = "Scheduled \(done) of \(ready.count) on Zernio"
        return done
    }

    /// Approve: through Zernio when `postsViaZernio`, else the Chrome path (X) or nothing (LinkedIn).
    /// Dry Run keeps the Chrome path, which only simulates.
    public func approve(_ draftId: String, now: Date = Date()) async {
        guard let idx = drafts.firstIndex(where: { $0.id == draftId }) else { return }
        guard postsViaZernio(drafts[idx]), let client = zernioClient(drafts[idx].platform) else {
            if drafts[idx].platform == .x { approveDraft(draftId, now: now) }
            return
        }
        if let refusal = cooldownRefusal(now: now) {
            statusMessage = refusal
            scheduleErrors[draftId] = refusal
            return
        }
        guard !zernioInFlight.contains(draftId) else { return }  // a double click sends once
        zernioInFlight.insert(draftId)
        scheduling.insert(draftId)
        scheduleErrors[draftId] = nil
        defer {
            zernioInFlight.remove(draftId)
            scheduling.remove(draftId)
        }
        let draft = drafts[idx]
        let at = max(draft.scheduledFor ?? now, now)
        do {
            // A LinkedIn draft's image (experiment) is uploaded first and goes out with the post.
            var imageUrl: String?
            if draft.platform == .linkedin, let file = draft.imageFile, let data = try? Data(contentsOf: imagesDir.appendingPathComponent(file)) {
                imageUrl = try await client.uploadImage(data, filename: file)
            }
            // Same draft, text, time and image give the same key: approving twice returns the same post.
            let post = try await client.schedule(
                text: draft.postText, platform: draft.platform,
                accountId: try await zernioAccount(client, draft.platform, linked: accounts.first { $0.id == draft.accountId }?.zernioAccountId),
                organizationUrn: accounts.first { $0.id == draft.accountId }?.zernioOrganizationUrn,
                at: at, timeZone: .current,
                idempotencyKey: Self.scheduleKey(draftId: draft.id, text: draft.postText + (imageUrl == nil ? "" : "|\(draft.imageFile ?? "")"), at: draft.scheduledFor),
                imageUrl: imageUrl
            )
            guard let i = drafts.firstIndex(where: { $0.id == draftId }) else { return }
            drafts[i].approved = true
            drafts[i].zernioPostId = post.id
            saveDrafts()
            var job = ExtensionJob(
                accountId: draft.accountId, accountLabel: currentLabel(draft), platform: draft.platform, action: .publishPost,
                text: draft.postText, dryRun: false, status: .scheduled
            )
            job.zernioPostId = post.id
            job.scheduledFor = at
            job.updatedAt = now
            if imageUrl != nil { job.imageStyle = draft.imageStyle }
            jobs.removeAll { $0.zernioPostId == post.id }
            jobs.insert(job, at: 0)
            saveJobs()
            log(level: .info, source: draft.accountLabel, message: "Scheduled on Zernio for \(at.formatted(date: .omitted, time: .shortened))\(draft.platform == .x ? " (\(ZernioClient.costLabel(for: draft.postText)))" : "")")
            statusMessage = "Scheduled on Zernio · \(at.formatted(date: .omitted, time: .shortened))"
            apply(post, now: now)  // a time already past publishes at once
        } catch {
            log(level: .error, source: draft.accountLabel, message: "Zernio approve failed: \(error.localizedDescription)")
            statusMessage = error.localizedDescription
            scheduleErrors[draftId] = "Zernio: \(error.localizedDescription)"
        }
    }

    /// X posts approved before the Zernio key was saved still wait for Chrome. With a key and Live mode,
    /// they move to Zernio instead. Each is taken off the Chrome list before any network call, so Chrome
    /// cannot pick it up while it moves; the job id is the one-time key, so a repeat never posts twice.
    public func moveChromeJobsToZernio(now: Date = Date()) async {
        guard let client = zernioClient(.x), !isDryRun, cooldownRefusal(now: now) == nil else { return }
        let waiting = jobs.filter {
            $0.status == .pending && $0.platform == .x && $0.action == .publishPost && !$0.dryRun && $0.zernioPostId == nil
        }
        guard !waiting.isEmpty else { return }
        let ids = Set(waiting.map(\.id))
        for i in jobs.indices where ids.contains(jobs[i].id) {
            jobs[i].status = .scheduled
            jobs[i].scheduledFor = now
            jobs[i].updatedAt = now
        }
        saveJobs()
        for job in waiting {
            do {
                let post = try await client.schedule(
                    text: job.text, platform: .x,
                    accountId: try await zernioAccount(client, .x, linked: accounts.first { $0.id == job.accountId }?.zernioAccountId),
                    at: now, timeZone: .current, idempotencyKey: job.id
                )
                guard let i = jobs.firstIndex(where: { $0.id == job.id }) else { continue }
                jobs[i].zernioPostId = post.id
                saveJobs()
                log(level: .info, source: job.accountLabel, message: "Moved an approved post from Chrome to Zernio (\(ZernioClient.costLabel(for: job.text)))")
                apply(post, now: now)
            } catch {
                guard let i = jobs.firstIndex(where: { $0.id == job.id }) else { continue }
                jobs[i].status = .failed
                jobs[i].resultMessage = "Could not move to Zernio: \(error.localizedDescription)"
                jobs[i].updatedAt = now
                saveJobs()
                log(level: .error, source: job.accountLabel, message: "Could not move a post to Zernio: \(error.localizedDescription)")
            }
        }
    }

    /// Undo Approve: cancels the Zernio post while it is still scheduled, else the Chrome path.
    /// The one-time key for scheduling a draft: the same draft, text and time give the same key (a double
    /// click never posts twice); after Unschedule and an edit or a new time, it is a new post.
    static func scheduleKey(draftId: String, text: String, at: Date?) -> String {
        var h: UInt64 = 5381
        for b in "\(text)|\(at.map { Int($0.timeIntervalSince1970) } ?? 0)".utf8 { h = (h &* 33) &+ UInt64(b) }
        return "\(draftId)-\(String(h, radix: 36))"
    }

    /// Moves a scheduled draft to a new time on Zernio, and its job with it.
    public func moveScheduled(_ draftId: String, to date: Date) async -> Bool {
        guard let idx = drafts.firstIndex(where: { $0.id == draftId }), let postId = drafts[idx].zernioPostId else { return false }
        guard let client = zernioClient(drafts[idx].platform) else {
            statusMessage = "Save the \(drafts[idx].platform.label) Zernio key again to move this post."
            return false
        }
        do {
            try await client.reschedule(id: postId, at: date, timeZone: .current)
            if let i = drafts.firstIndex(where: { $0.id == draftId }) { drafts[i].scheduledFor = date }
            saveDrafts()
            for j in jobs.indices where jobs[j].zernioPostId == postId { jobs[j].scheduledFor = date }
            saveJobs()
            statusMessage = "Moved to \(date.formatted(date: .abbreviated, time: .shortened)) on Zernio"
            return true
        } catch {
            statusMessage = "Could not move it on Zernio: \(error.localizedDescription)"
            return false
        }
    }

    public func undoApprove(_ draftId: String) async {
        guard let idx = drafts.firstIndex(where: { $0.id == draftId }) else { return }
        guard let postId = drafts[idx].zernioPostId else {
            unapproveDraft(draftId)
            return
        }
        guard let client = zernioClient(drafts[idx].platform) else {
            statusMessage = "Save the \(drafts[idx].platform.label) Zernio key again to cancel this post."
            return
        }
        do {
            try await client.delete(id: postId)
            guard let i = drafts.firstIndex(where: { $0.id == draftId }) else { return }
            drafts[i].approved = nil
            drafts[i].zernioPostId = nil
            saveDrafts()
            jobs.removeAll { $0.zernioPostId == postId }
            saveJobs()
            statusMessage = "Cancelled on Zernio"
        } catch {
            statusMessage = "Could not cancel on Zernio: \(error.localizedDescription)"
        }
    }

    /// Retry a failed post: Zernio's own retry for a Zernio post (the same post, never a copy).
    public func retry(_ jobId: String, now: Date = Date()) async {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }), jobs[idx].status == .failed else { return }
        guard let postId = jobs[idx].zernioPostId else {
            retryJob(id: jobId, now: now)
            return
        }
        if let refusal = cooldownRefusal(now: now) {
            statusMessage = refusal
            return
        }
        guard let client = zernioClient(jobs[idx].platform) else {
            statusMessage = "Save the \(jobs[idx].platform.label) Zernio key again to retry."
            return
        }
        do {
            let post = try await client.retry(id: postId)
            guard let i = jobs.firstIndex(where: { $0.id == jobId }) else { return }
            jobs[i].status = .scheduled
            jobs[i].resultMessage = nil
            jobs[i].updatedAt = now
            saveJobs()
            apply(post, now: now)
            statusMessage = "Retried on Zernio"
        } catch {
            statusMessage = "Zernio retry failed: \(error.localizedDescription)"
        }
    }

    /// Discard a failed post: also removes it from Zernio.
    public func discard(_ jobId: String) async {
        guard let idx = jobs.firstIndex(where: { $0.id == jobId }), jobs[idx].status == .failed else { return }
        if let postId = jobs[idx].zernioPostId, let client = zernioClient(jobs[idx].platform) {
            try? await client.delete(id: postId)
        }
        discardJob(id: jobId)
    }

    /// Asks Zernio about posts whose time has come, at most once a minute.
    public func checkZernioPosts(now: Date = Date(), force: Bool = false) async {
        if zernioChecking { return }
        if !force, let last = lastZernioCheckAt, now.timeIntervalSince(last) < Self.zernioCheckEvery { return }
        let due = jobs.filter { $0.status == .scheduled && $0.zernioPostId != nil && ($0.scheduledFor ?? now) <= now }
        guard !due.isEmpty else { return }
        zernioChecking = true
        defer { zernioChecking = false }
        lastZernioCheckAt = now
        for job in due {
            guard let postId = job.zernioPostId, let client = zernioClient(job.platform) else { continue }
            do {
                apply(try await client.post(id: postId), now: now)
            } catch ZernioError.http(404, _) {
                markZernioFailed(postId: postId, message: "Zernio: the post was deleted in Zernio.", now: now)
            } catch {
                // Network trouble: try again next minute.
            }
        }
    }

    /// Records what Zernio reports: posted (with its link) or failed (with Zernio's reason).
    func apply(_ post: ZernioPost, now: Date) {
        guard let idx = jobs.firstIndex(where: { $0.zernioPostId == post.id }) else { return }
        if post.isPublished {
            jobs[idx].status = .completed
            jobs[idx].postUrl = post.postUrl
            jobs[idx].resultMessage = "Posted via Zernio"
            jobs[idx].updatedAt = now
            let job = jobs[idx]
            saveJobs()
            drafts.removeAll { $0.zernioPostId == post.id }
            saveDrafts()
            if let accIdx = accounts.firstIndex(where: { $0.id == job.accountId }) {
                accounts[accIdx].postsSentToday += 1
                accounts[accIdx].lastRunAt = now
                saveAccounts()
            }
            log(level: .info, source: job.accountLabel, message: "Posted via Zernio: \(post.postUrl ?? "ok")")
        } else if post.isFailed {
            let reason = post.errorMessage ?? "Zernio reported \(post.status)"
            markZernioFailed(postId: post.id, message: "Zernio: \(reason)", now: now)
            if let category = post.errorCategory, Self.zernioWarningCategories.contains(category) {
                recordWarning(source: jobs[idx].accountLabel, reason: category, now: now)
            }
        }
    }

    private func markZernioFailed(postId: String, message: String, now: Date) {
        guard let idx = jobs.firstIndex(where: { $0.zernioPostId == postId }) else { return }
        jobs[idx].status = .failed
        jobs[idx].resultMessage = message
        jobs[idx].updatedAt = now
        saveJobs()
        drafts.removeAll { $0.zernioPostId == postId }
        saveDrafts()
        log(level: .error, source: jobs[idx].accountLabel, message: "PUBLISH_POST failed: \(message)")
    }

    private func zernioAccount(_ client: ZernioClient, _ platform: SocialPlatform, linked: String? = nil) async throws -> String {
        if let linked, !linked.isEmpty { return linked }
        if platform == .x {
            if let id = zernioAccountId { return id }
            let id = try await client.xAccount().id
            zernioAccountId = id
            return id
        }
        if let id = zernioLinkedInAccountId { return id }
        guard let id = try await client.account(.linkedin)?.id else { throw ZernioError.noLinkedInAccount }
        zernioLinkedInAccountId = id
        return id
    }
}
