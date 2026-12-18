import Foundation

extension AppStateStore {
    @discardableResult
    public func ingestBookmarks(_ payloads: [BookmarkIngestPayload]) -> (added: Int, skipped: Int) {
        var existingIds = Set(bookmarks.map(\.id))
        var added = 0
        var skipped = 0
        let iso = ISO8601DateFormatter()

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

            let savedDate = payload.savedAt.flatMap { iso.date(from: $0) } ?? Date()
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
            bookmarks.insert(contentsOf: newItems, at: 0)
            saveBookmarks()
            statusMessage = "Saved \(added) new bookmark\(added == 1 ? "" : "s")"
            log(level: .info, source: "bookmarks", message: "Ingested \(added) new bookmark(s), skipped \(skipped) duplicate/empty.")
        }
        return (added, skipped)
    }

    public func knownBookmarkPostIds(platform: SocialPlatform? = nil, limit: Int = 200) -> [String] {
        let filtered = platform == nil ? bookmarks : bookmarks.filter { $0.platform == platform }
        return Array(filtered.prefix(limit).map(\.postId))
    }

    public func enqueueBookmarkSyncJob(platform: SocialPlatform) -> ExtensionJob {
        let targetUrl = platform == .x
            ? "https://x.com/i/bookmarks"
            : "https://www.linkedin.com/my-items/saved-posts/"
        let account = accounts.first(where: { $0.platform == platform })
        let job = ExtensionJob(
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
                model: config.claudeModel,
                session: session
            )
            recordAnthropicUsage(inputTokens: inTok, outputTokens: outTok)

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
