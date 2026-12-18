import AppKit
import SwiftUI
import XRepMacCore

/// Bookmarks library: collected from X & LinkedIn via the Chrome extension,
/// categorized & enriched locally by Claude, and ready to send into Write.
struct BookmarksView: View {
    @ObservedObject var store: AppStateStore
    @State private var platformFilter: String = "all"
    @State private var categoryFilter: String = "All"
    @State private var intentFilter: String = "All"
    @State private var searchText: String = ""

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 12)]

    private var xCount: Int { store.bookmarks.filter { $0.platform == .x }.count }
    private var liCount: Int { store.bookmarks.filter { $0.platform == .linkedin }.count }
    private var pendingCount: Int { store.bookmarks.filter { $0.enrichmentStatus == .pending }.count }
    private var enrichedCount: Int { store.bookmarks.filter { $0.enrichmentStatus == .enriched }.count }
    private var ideaCount: Int { store.bookmarks.filter { $0.intent == .postIdea || $0.intent == .toTry }.count }

    private var categories: [String] {
        let existing = Set(store.bookmarks.map(\.category)).filter { !$0.isEmpty }
        let ordered = BookmarkEnricher.defaultCategories.filter { existing.contains($0) }
        let extras = existing.subtracting(BookmarkEnricher.defaultCategories).sorted()
        return ["All"] + ordered + extras + (existing.contains("Uncategorized") && !ordered.contains("Uncategorized") ? [] : [])
    }

    private var filteredBookmarks: [BookmarkItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.bookmarks.filter { item in
            if platformFilter == "x" && item.platform != .x { return false }
            if platformFilter == "linkedin" && item.platform != .linkedin { return false }
            if categoryFilter != "All" && item.category != categoryFilter { return false }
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
                    BookmarkStatCard(title: "Enriched", value: "\(enrichedCount)", note: pendingCount == 0 ? "all categorized" : "\(pendingCount) waiting for Claude", icon: "sparkles")
                    BookmarkStatCard(title: "Actionable", value: "\(ideaCount)", note: "Post Idea or To Try", icon: "lightbulb")
                    BookmarkStatCard(title: "Chrome bridge", value: store.extensionConnected ? "Live" : "Idle", note: "zero cookie scraping", icon: "network")
                }

                syncBanner
                controlsRow

                if filteredBookmarks.isEmpty {
                    emptyState
                } else {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(filteredBookmarks) { item in
                            bookmarkCard(item)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 1100, alignment: .leading)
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

            Picker("Category", selection: $categoryFilter) {
                ForEach(categories, id: \.self) { cat in
                    Text(cat).tag(cat)
                }
            }
            .labelsHidden()
            .frame(width: 150)

            Picker("Intent", selection: $intentFilter) {
                Text("All Intents").tag("All")
                ForEach(BookmarkIntent.allCases, id: \.rawValue) { intent in
                    Text(intent.rawValue).tag(intent.rawValue)
                }
            }
            .labelsHidden()
            .frame(width: 130)

            TextField("Search summaries, authors, tags…", text: $searchText)
                .textFieldStyle(.roundedBorder)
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
                    Text(item.authorHandle.isEmpty ? item.authorName : "\(item.authorName) · \(item.authorHandle)")
                        .font(.headline)
                        .lineLimit(1)
                    Text(item.category)
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                    Text(item.intent.rawValue)
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18), in: Capsule())
                        .foregroundStyle(Color.orange)
                    Spacer()
                    Text(item.savedAt, style: .relative)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                    if !item.tags.isEmpty {
                        Text(item.tags.map { "#\($0)" }.joined(separator: "  "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let url = URL(string: item.postUrl) {
                        Button("Open") { NSWorkspace.shared.open(url) }
                            .controlSize(.small)
                    }
                    Button("Re-enrich") {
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
