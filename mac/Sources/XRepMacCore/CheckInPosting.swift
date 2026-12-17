import Foundation

/// The X daily check-in, posted through Zernio instead of Chrome typing (Settings → Automation →
/// Tracks → Posted through: Zernio). Once a day XRep Studio writes the check-in and schedules it on
/// Zernio at a random time in the window, on the same cadence as before. It stays automatic, as it
/// was in Chrome. The Chrome extension skips the check-in whenever `dailyPost.via` is "zernio".
extension AppStateStore {
    /// How long to wait before trying again after Zernio or Claude failed.
    static let checkInRetryAfter: TimeInterval = 10 * 60

    /// True when the check-in is set to go through Zernio.
    public var checkInViaZernio: Bool {
        ExtensionSettingsDocument(data: extensionSettingsData()).string("dailyPost.via") == "zernio"
    }

    /// The scheduled check-in still to go out, if any.
    public var nextCheckIn: ExtensionJob? {
        jobs.filter { $0.accountLabel == Self.checkInLabel && $0.status == .scheduled }
            .min { ($0.scheduledFor ?? .distantFuture) < ($1.scheduledFor ?? .distantFuture) }
    }

    static let checkInLabel = "Daily check-in"

    /// What the extension popup's Daily Check-In card shows when the Mac posts it through Zernio
    /// (GET /checkin). `next` is "scheduled" (with nextAt), "today" (window still to come), "tomorrow"
    /// (today's is out) or "rest" (skipped today to keep 4–5 days a week, or the window passed).
    public func checkInStatus(now: Date = Date(), calendar: Calendar = .current) -> [String: Any] {
        let doc = ExtensionSettingsDocument(data: extensionSettingsData())
        var out: [String: Any] = [
            "ok": true,
            "via": doc.string("dailyPost.via"),
            "enabled": doc.bool("dailyPost.enabled"),
            "windowStart": doc.string("dailyPost.windowStart", default: "19:30"),
            "windowEnd": doc.string("dailyPost.windowEnd", default: "21:30"),
        ]
        let posted = jobs.filter { $0.accountLabel == Self.checkInLabel && $0.status == .completed }
            .max { ($0.updatedAt ?? $0.createdAt) < ($1.updatedAt ?? $1.createdAt) }
        if let posted {
            out["lastAt"] = Int(((posted.updatedAt ?? posted.createdAt).timeIntervalSince1970 * 1000).rounded())
            if let url = posted.postUrl { out["lastUrl"] = url }
        }
        let today = Self.dayKey(now, calendar)
        if let next = nextCheckIn, let at = next.scheduledFor {
            out["next"] = "scheduled"
            out["nextAt"] = Int((at.timeIntervalSince1970 * 1000).rounded())
        } else if config.checkInDay != today {
            out["next"] = "today"
        } else if (config.checkInDays ?? []).contains(today) {
            out["next"] = "tomorrow"
        } else {
            out["next"] = "rest"
        }
        return out
    }

    /// With an X Zernio key and no choice made yet, the check-in moves to Zernio once.
    public func defaultCheckInToZernio() {
        var doc = ExtensionSettingsDocument(data: extensionSettingsData())
        guard doc.string("dailyPost.via").isEmpty, zernioClient(.x) != nil else { return }
        doc.set("dailyPost.via", "zernio")
        if let data = try? doc.data() { saveExtensionSettings(data) }
        // Chrome may already have posted today's check-in: Zernio starts tomorrow.
        config.checkInDay = Self.dayKey(Date(), .current)
        saveConfig()
    }

    /// Decides today's check-in once: skip (cadence, window passed) or schedule it on Zernio.
    public func scheduleCheckInIfDue(now: Date = Date(), calendar: Calendar = .current, random: () -> Double = { Double.random(in: 0..<1) }) async {
        let doc = ExtensionSettingsDocument(data: extensionSettingsData())
        guard doc.bool("dailyPost.enabled"), doc.string("dailyPost.via") == "zernio" else { return }
        let today = Self.dayKey(now, calendar)
        guard config.checkInDay != today, !isDryRun, cooldownRefusal(now: now) == nil else { return }
        if let last = lastCheckInAttemptAt, now.timeIntervalSince(last) < Self.checkInRetryAfter { return }
        guard let client = zernioClient(.x) else { return }

        let template = doc.string("dailyPost.template").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else { return }
        guard let at = Self.checkInTime(
            now: now, start: doc.string("dailyPost.windowStart", default: "19:30"),
            end: doc.string("dailyPost.windowEnd", default: "21:30"), calendar: calendar, random: random
        ) else {
            markCheckInDecided(today, scheduled: false)  // the window has passed today
            return
        }
        if doc.string("dailyPost.frequency", default: "4_5_per_week") == "4_5_per_week",
           !Self.checkInToday(recent: config.checkInDays ?? [], today: now, calendar: calendar, random: random) {
            markCheckInDecided(today, scheduled: false)
            log(level: .info, source: Self.checkInLabel, message: "Skipped today to keep 4–5 days a week.")
            return
        }

        lastCheckInAttemptAt = now
        let text = doc.bool("dailyPost.varyWithClaude") ? await varyCheckIn(template) : template
        do {
            let accountId = try await client.xAccount().id
            // One check-in per day: the day is the one-time key, so a retry never posts twice.
            let post = try await client.schedule(
                text: text, platform: .x, accountId: accountId, at: at, timeZone: .current, idempotencyKey: "checkin-\(today)"
            )
            let xAccount = accounts.first { $0.platform == .x }
            var job = ExtensionJob(
                accountId: xAccount?.id ?? "", accountLabel: Self.checkInLabel, platform: .x, action: .publishPost,
                text: text, dryRun: false, status: .scheduled
            )
            job.zernioPostId = post.id
            job.scheduledFor = at
            job.updatedAt = now
            jobs.removeAll { $0.zernioPostId == post.id }
            jobs.insert(job, at: 0)
            saveJobs()
            markCheckInDecided(today, scheduled: true)
            log(level: .info, source: Self.checkInLabel, message: "Scheduled on Zernio for \(at.formatted(date: .omitted, time: .shortened)) (\(ZernioClient.costLabel(for: text)))")
            apply(post, now: now)
        } catch {
            log(level: .error, source: Self.checkInLabel, message: "Could not schedule on Zernio: \(error.localizedDescription). Trying again in 10 minutes.")
        }
    }

    private func markCheckInDecided(_ day: String, scheduled: Bool) {
        config.checkInDay = day
        if scheduled { config.checkInDays = Array(((config.checkInDays ?? []).filter { $0 != day } + [day]).suffix(7)) }
        saveConfig()
    }

    /// A random time in the window, at least 2 minutes from now; nil once the window has passed.
    static func checkInTime(now: Date, start: String, end: String, calendar: Calendar, random: () -> Double) -> Date? {
        let day = calendar.startOfDay(for: now)
        guard let s = SocialAccountProfile.minutes(of: start), let e = SocialAccountProfile.minutes(of: end),
              let startAt = calendar.date(byAdding: .minute, value: s, to: day),
              let endAt = calendar.date(byAdding: .minute, value: e, to: day), endAt > startAt else { return nil }
        let from = max(startAt, now.addingTimeInterval(120))
        guard from < endAt else { return nil }
        return from.addingTimeInterval(endAt.timeIntervalSince(from) * random())
    }

    /// The same cadence Chrome used: at most 5 of the last 7 days, about 4.5 a week.
    static func checkInToday(recent: [String], today: Date, calendar: Calendar, random: () -> Double) -> Bool {
        let lastSix = (1...6).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }.map { dayKey($0, calendar) }
        let count = recent.filter { lastSix.contains($0) }.count
        if count >= 5 { return false }
        if count <= 2 { return true }
        return random() < 0.65
    }

    /// Rewords the check-in so X does not see the same text every day. Falls back to the template.
    private func varyCheckIn(_ template: String) async -> String {
        let system = """
        You rewrite a short X (Twitter) networking check-in post so it keeps the exact same meaning and \
        friendly energy while changing phrasing slightly each day so X does not flag it as duplicate spam. \
        Never ask readers to like, reply, comment, follow, connect, repost or copy a link, and use no hashtags. \
        Keep it under 220 characters, 1-2 lines, and output ONLY the post text with no quotes.
        """
        do {
            let res = try await ClaudeService.callText(
                apiKey: secrets.value("anthropicApiKey"), model: config.claudeModel, systemPrompt: system,
                userPrompt: "Create one fresh natural variation of this daily check-in post:\n\"\(template)\"", maxTokens: 120
            )
            recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
            let text = res.text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
            return text.isEmpty ? template : text
        } catch {
            return template
        }
    }
}
