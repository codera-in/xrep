import Foundation

extension AppStateStore {
    @discardableResult
    public func ingestBookmarks(_ payloads: [BookmarkIngestPayload]) -> (added: Int, skipped: Int) {
        var existingIds = Set(bookmarks.map(\.id))
        var added = 0
        var skipped = 0
        let iso = ISO8601DateFormatter()
        let isoMs = ISO8601DateFormatter()
        isoMs.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var newItems: [BookmarkItem] = []
        for payload in payloads {
            let postId = payload.postId.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawText = payload.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !postId.isEmpty, !rawText.isEmpty else {
                skipped += 1
                continue
            }
            let canonical = BookmarkItem.canonicalId(platform: payload.platform, postId: postId)
            guard !existingIds.contains(canonical) else {
                skipped += 1
                continue
            }
            existingIds.insert(canonical)

            // X gives times with milliseconds ("2026-12-17T10:00:00.000Z").
            let savedDate = payload.savedAt.flatMap { iso.date(from: $0) ?? isoMs.date(from: $0) } ?? Date()
            let links = (payload.externalLinks ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            newItems.append(BookmarkItem(
                platform: payload.platform,
                postId: postId,
                postUrl: payload.postUrl,
                authorName: payload.authorName.trimmingCharacters(in: .whitespacesAndNewlines),
                authorHandle: payload.authorHandle.trimmingCharacters(in: .whitespacesAndNewlines),
                rawText: rawText,
                externalLinks: links,
                savedAt: savedDate
            ))
            added += 1
        }

        if !newItems.isEmpty {
            Self.cleanLinkedInHeaders(&newItems)
            bookmarks.insert(contentsOf: newItems, at: 0)
            saveBookmarks()
            statusMessage = "Saved \(added) new bookmark\(added == 1 ? "" : "s")"
            log(level: .info, source: "bookmarks", message: "Ingested \(added) new bookmark(s), skipped \(skipped) duplicate/empty.")
        }
        return (added, skipped)
    }

    /// Moves the "Status is offline Name • 2nd • Headline 3d •" header out of LinkedIn post text into
    /// the author fields. Returns how many bookmarks changed.
    @discardableResult
    public static func cleanLinkedInHeaders(_ items: inout [BookmarkItem]) -> Int {
        var changed = 0
        for i in items.indices where items[i].platform == .linkedin {
            guard let header = LinkedInHeader.split(items[i].rawText) else { continue }
            items[i].authorName = header.name
            items[i].authorHandle = header.headline
            items[i].rawText = header.body
            changed += 1
        }
        return changed
    }

    /// How often Chrome re-reads each platform's saved posts on its own.
    public static let bookmarkSyncEvery: TimeInterval = 6 * 3600
    /// Pause after a failed automatic enrichment.
    static let bookmarkEnrichRetrySeconds: TimeInterval = 900

    /// Queues a bookmark sync for each platform with an account when the last one is older than
    /// `bookmarkSyncEvery`, while Chrome is connected. Read-only: it scrolls the saved-posts page.
    public func syncBookmarksIfDue(now: Date = Date()) {
        guard extensionConnected, cooldownRefusal(now: now) == nil else { return }
        for platform in SocialPlatform.allCases where accounts.contains(where: { $0.platform == platform }) {
            let recent = jobs.contains { job in
                job.action == .syncBookmarks && job.platform == platform
                    && (job.status == .pending || job.status == .dispatched
                        || now.timeIntervalSince(job.createdAt) < Self.bookmarkSyncEvery)
            }
            if !recent {
                _ = enqueueBookmarkSyncJob(platform: platform, now: now)
                log(level: .info, source: "bookmarks", message: "Automatic \(platform.label) bookmark sync queued.")
            }
        }
    }

    /// Titles and summarizes new bookmarks with Haiku (about $0.001 each), 10 at a time.
    /// Quietly does nothing without an Anthropic key; waits 15 minutes after a failure.
    public func autoEnrichBookmarks(now: Date = Date()) async {
        guard !bookmarksEnriching, bookmarks.contains(where: { $0.enrichmentStatus == .pending }) else { return }
        if let retry = bookmarkEnrichRetryAt, now < retry { return }
        guard !secrets.value("anthropicApiKey").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let done = await enrichPendingBookmarks()
        if done == 0 { bookmarkEnrichRetryAt = now.addingTimeInterval(Self.bookmarkEnrichRetrySeconds) }
    }

    /// Pause after a failed Jev tagging run, so a bad key or outage is not retried every 15 seconds.
    static let bookmarkTagRetrySeconds: TimeInterval = 600

    /// Tags bookmarks Jev has not seen yet (one Jev call each). Runs from the scheduler, so new saves,
    /// app start and older bookmarks are all covered. Quietly does nothing without a Jev key.
    @discardableResult
    public func tagUntaggedBookmarks(session: URLSession = .shared, now: Date = Date()) async -> Int {
        guard !bookmarksTagging else { return 0 }
        if let retry = bookmarkTagRetryAt, now < retry { return 0 }
        let key = secrets.value("typesafeApiKey").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return 0 }
        let untagged = Array(bookmarks.filter { $0.topics == nil }.prefix(BookmarkTagger.tagBatchSize))
        guard !untagged.isEmpty else { return 0 }

        bookmarksTagging = true
        defer { bookmarksTagging = false }
        var tagged = 0
        for item in untagged {
            do {
                let topics = try await BookmarkTagger.tag(item, key: key, session: session)
                recordJevUsage()
                guard let idx = bookmarks.firstIndex(where: { $0.id == item.id }) else { continue }
                bookmarks[idx].topics = topics
                tagged += 1
            } catch {
                bookmarkTagRetryAt = now.addingTimeInterval(Self.bookmarkTagRetrySeconds)
                log(level: .error, source: "bookmarks", message: "Jev tagging stopped: \(error.localizedDescription). Retrying in 10 min.")
                break
            }
        }
        if tagged > 0 {
            saveBookmarks()
            log(level: .info, source: "bookmarks", message: "Jev tagged \(tagged) bookmark(s).")
        }
        return tagged
    }

    public func knownBookmarkPostIds(platform: SocialPlatform? = nil, limit: Int = 200) -> [String] {
        let filtered = platform == nil ? bookmarks : bookmarks.filter { $0.platform == platform }
        return Array(filtered.prefix(limit).map(\.postId))
    }

    public func enqueueBookmarkSyncJob(platform: SocialPlatform, now: Date = Date()) -> ExtensionJob {
        // X moved Bookmarks into History (x.com/i/bookmarks redirects there), Dec 2026.
        let targetUrl = platform == .x
            ? "https://x.com/i/history"
            : "https://www.linkedin.com/my-items/saved-posts/"
        let account = accounts.first(where: { $0.platform == platform })
        let job = ExtensionJob(
            createdAt: now,
            accountId: account?.id ?? "",
            accountLabel: account?.label ?? platform.label,
            platform: platform,
            action: .syncBookmarks,
            text: "",
            targetUrl: targetUrl,
            dryRun: false,
            status: .pending
        )
        jobs.insert(job, at: 0)
        saveJobs()
        statusMessage = "Queued \(platform.label) bookmark sync for Chrome"
        return job
    }

    public func deleteBookmark(id: String) {
        bookmarks.removeAll { $0.id == id }
        saveBookmarks()
    }

    public func markBookmarkForReenrich(id: String) {
        guard let idx = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[idx].enrichmentStatus = .pending
        saveBookmarks()
    }

    @discardableResult
    public func enrichPendingBookmarks(batchSize: Int = 10, session: URLSession = .shared) async -> Int {
        let apiKey = secrets.value("anthropicApiKey").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            statusMessage = "Save an Anthropic API key in Settings to enrich bookmarks."
            return 0
        }
        let pending = Array(bookmarks.filter { $0.enrichmentStatus == .pending }.prefix(batchSize))
        guard !pending.isEmpty else { return 0 }

        bookmarksEnriching = true
        defer { bookmarksEnriching = false }

        do {
            let (results, inTok, outTok) = try await BookmarkEnricher.enrichBatch(
                items: pending,
                apiKey: apiKey,
                model: BookmarkEnricher.model,
                session: session
            )
            recordAnthropicUsage(inputTokens: inTok, outputTokens: outTok, model: BookmarkEnricher.model)

            let byId = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
            var enrichedCount = 0

            for item in pending {
                guard let idx = bookmarks.firstIndex(where: { $0.id == item.id }) else { continue }
                if let res = byId[item.id] {
                    bookmarks[idx].category = res.category
                    bookmarks[idx].intent = res.intent
                    bookmarks[idx].tags = res.tags
                    bookmarks[idx].summary = res.summary
                    bookmarks[idx].takeaway = res.takeaway
                    if !res.title.isEmpty { bookmarks[idx].title = res.title }
                    bookmarks[idx].enrichmentStatus = .enriched
                    enrichedCount += 1
                } else {
                    bookmarks[idx].enrichmentStatus = .failed
                }
                if bookmarks[idx].linkTitle == nil, let firstLink = bookmarks[idx].externalLinks.first {
                    bookmarks[idx].linkTitle = await BookmarkEnricher.fetchLinkTitle(urlString: firstLink, session: session)
                }
            }

            saveBookmarks()
            statusMessage = "Enriched \(enrichedCount) bookmark\(enrichedCount == 1 ? "" : "s")"
            log(level: .info, source: "bookmarks", message: "Enriched \(enrichedCount)/\(pending.count) pending bookmarks.")
            return enrichedCount
        } catch {
            log(level: .error, source: "bookmarks", message: "Bookmark enrichment failed: \(error.localizedDescription)")
            statusMessage = "Bookmark enrichment failed"
            return 0
        }
    }
}
