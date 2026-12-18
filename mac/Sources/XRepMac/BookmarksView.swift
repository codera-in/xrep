import AppKit
import SwiftUI
import XRepMacCore

/// Bookmarks library: collected from X & LinkedIn via the Chrome extension,
/// categorized & enriched locally by Claude, and ready to send into Write.
struct BookmarksView: View {
    @ObservedObject var store: AppStateStore
    @State private var platformFilter: String = "all"
    @State private var topicFilter: String?
    @State private var intentFilter: String = "All"
    @State private var searchText: String = ""

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 12)]
    /// Cards sit side by side once each can be this wide; one per row in a narrow window.
    private let cardColumns = [GridItem(.adaptive(minimum: 420), spacing: 10, alignment: .top)]

    private var xCount: Int { store.bookmarks.filter { $0.platform == .x }.count }
    private var liCount: Int { store.bookmarks.filter { $0.platform == .linkedin }.count }
    private var pendingCount: Int { store.bookmarks.filter { $0.enrichmentStatus == .pending }.count }
    private var enrichedCount: Int { store.bookmarks.filter { $0.enrichmentStatus == .enriched }.count }
    private var taggedCount: Int { store.bookmarks.filter { $0.topics != nil }.count }

    private func topicCount(_ topic: BookmarkTopic) -> Int {
        store.bookmarks.filter { $0.topics?.contains(topic.rawValue) == true }.count
    }

    private var taggedNote: String {
        if !store.hasSecret("typesafeApiKey") { return "add a Jev key in Settings" }
        if store.bookmarksTagging { return "tagging…" }
        let waiting = store.bookmarks.count - taggedCount
        return waiting == 0 ? "automatically when saved" : "\(waiting) waiting for Jev"
    }

    private var filteredBookmarks: [BookmarkItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.bookmarks.filter { item in
            if platformFilter == "x" && item.platform != .x { return false }
            if platformFilter == "linkedin" && item.platform != .linkedin { return false }
            if let topic = topicFilter, item.topics?.contains(topic) != true { return false }
            if intentFilter != "All" && item.intent.rawValue != intentFilter { return false }
            if !q.isEmpty {
                let hay = [
                    item.authorName,
                    item.authorHandle,
                    item.summary,
                    item.takeaway,
                    item.rawText,
                    item.linkTitle ?? "",
                    item.tags.joined(separator: " "),
                    (item.topics ?? []).joined(separator: " "),
                ].joined(separator: " ").lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                ServiceIssuesBanner(store: store)

                LazyVGrid(columns: columns, spacing: 12) {
                    BookmarkStatCard(title: "Total saved", value: "\(store.bookmarks.count)", note: "X \(xCount) · LinkedIn \(liCount)", icon: "bookmark")
                    BookmarkStatCard(title: "Tagged by Jev", value: "\(taggedCount)", note: taggedNote, icon: "tag")
                    BookmarkStatCard(title: "Summarized", value: "\(enrichedCount)", note: pendingCount == 0 ? "all summarized" : "\(pendingCount) waiting · Enrich with Claude", icon: "sparkles")
                    BookmarkStatCard(title: "Chrome bridge", value: store.extensionConnected ? "Live" : "Idle", note: "zero cookie scraping", icon: "network")
                }

                syncBanner
                controlsRow
                topicChips

                if filteredBookmarks.isEmpty {
                    emptyState
                } else {
                    LazyVGrid(columns: cardColumns, alignment: .leading, spacing: 10) {
                        ForEach(filteredBookmarks) { item in
                            bookmarkCard(item)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Bookmarks").font(.largeTitle.bold())
            Spacer()
            HStack(spacing: 14) {
                StatusDot(on: store.extensionConnected, label: "Chrome")
                StatusDot(on: store.hasSecret("anthropicApiKey"), label: "Claude")
            }
            .font(.caption)
        }
    }

    private var syncBanner: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Extension-captured bookmarks · Zero cookie scraping")
                    .font(.headline)
                Text("Chrome captures Save/Bookmark clicks automatically, or runs a paced DOM scroll sync on your saved posts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if pendingCount > 0 {
                Button(store.bookmarksEnriching ? "Enriching…" : "Enrich \(pendingCount) pending") {
                    Task { await store.enrichPendingBookmarks() }
                }
                .disabled(store.bookmarksEnriching)
            }
            Menu("Sync via Chrome") {
                Button("Sync X Bookmarks") {
                    _ = store.enqueueBookmarkSyncJob(platform: .x)
                }
                Button("Sync LinkedIn Saved") {
                    _ = store.enqueueBookmarkSyncJob(platform: .linkedin)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.extensionConnected)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var controlsRow: some View {
        HStack(spacing: 10) {
            Picker("", selection: $platformFilter) {
                Text("All  \(store.bookmarks.count)").tag("all")
                Text("X  \(xCount)").tag("x")
                Text("LinkedIn  \(liCount)").tag("linkedin")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Picker("Intent", selection: $intentFilter) {
                Text("All Intents").tag("All")
                ForEach(BookmarkIntent.allCases, id: \.rawValue) { intent in
                    Text(intent.rawValue).tag(intent.rawValue)
                }
            }
            .labelsHidden()
            .frame(width: 130)

            TextField("Search text, authors, tags…", text: $searchText)
                .textFieldStyle(.roundedBorder)
        }
    }

    private var topicChips: some View {
        HStack(spacing: 6) {
            TopicChip(label: "All tags", count: store.bookmarks.count, on: topicFilter == nil) { topicFilter = nil }
            ForEach(BookmarkTopic.allCases, id: \.rawValue) { topic in
                TopicChip(label: topic.rawValue, count: topicCount(topic), on: topicFilter == topic.rawValue) {
                    topicFilter = topicFilter == topic.rawValue ? nil : topic.rawValue
                }
            }
        }
    }

    private var emptyState: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(store.bookmarks.isEmpty ? "No bookmarks collected yet" : "No bookmarks match these filters")
                    .font(.headline)
                Text(store.bookmarks.isEmpty
                     ? "Click Bookmark on X or Save on LinkedIn while browsing, or choose Sync via Chrome above."
                     : "Try clearing your search or switching platform/category filters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    @ViewBuilder
    private func bookmarkCard(_ item: BookmarkItem) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(item.platform.label)
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            item.platform == .x ? Color.blue.opacity(0.2) : Color.indigo.opacity(0.25),
                            in: Capsule()
                        )
                    Text(item.authorName)
                        .font(.headline)
                        .lineLimit(1)
                    if !item.authorHandle.isEmpty {
                        Text(item.authorHandle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(item.savedAt, style: .relative)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }

                HStack(spacing: 6) {
                    ForEach(item.topics ?? [], id: \.self) { topic in
                        Text(topic)
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                    if item.topics == nil {
                        Text(store.hasSecret("typesafeApiKey") ? "Tagging…" : "No tags yet")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(item.intent.rawValue)
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.orange)
                }

                if !item.summary.isEmpty {
                    Text(item.summary)
                        .font(.body)
                }

                if !item.takeaway.isEmpty {
                    Text("Takeaway: \(item.takeaway)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(item.rawText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                if let linkTitle = item.linkTitle, let linkUrl = item.externalLinks.first {
                    Text("↗ \(linkTitle) (\(linkUrl))")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                } else if let linkUrl = item.externalLinks.first {
                    Text("↗ \(linkUrl)")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    Spacer()
                    if let url = URL(string: item.postUrl) {
                        Button("Open") { NSWorkspace.shared.open(url) }
                            .controlSize(.small)
                    }
                    Button(item.enrichmentStatus == .enriched ? "Re-enrich" : "Enrich") {
                        store.markBookmarkForReenrich(id: item.id)
                        Task { await store.enrichPendingBookmarks() }
                    }
                    .controlSize(.small)
                    .disabled(store.bookmarksEnriching)

                    Button("Remove", role: .destructive) {
                        store.deleteBookmark(id: item.id)
                    }
                    .controlSize(.small)

                    Button("Send to Write") {
                        let seed = [item.summary.isEmpty ? String(item.rawText.prefix(200)) : item.summary, item.takeaway]
                            .filter { !$0.isEmpty }
                            .joined(separator: "\n")
                        store.plan.topic = seed
                        store.savePlan()
                        NotificationCenter.default.post(name: .xrepOpenWrite, object: nil)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
    }
}

private struct BookmarkStatCard: View {
    let title: String
    let value: String
    let note: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: icon).foregroundStyle(.secondary)
            }
            Text(value).font(.system(size: 26, weight: .bold, design: .rounded))
            Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.18)))
    }
}

private struct TopicChip: View {
    let label: String
    let count: Int
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                Text("\(count)").foregroundStyle(on ? Color.white.opacity(0.8) : Color.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(on ? Color.accentColor : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(on ? Color.accentColor : Color.secondary.opacity(0.3)))
            .foregroundStyle(on ? Color.white : Color.primary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct StatusDot: View {
    let on: Bool
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(on ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
            Text(label)
        }
    }
}
