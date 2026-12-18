import AppKit
import SwiftUI
import XRepMacCore

/// "Save to archive": pick or type a group, then Save.
struct ArchiveSavePopover: View {
    @ObservedObject var store: AppStateStore
    @Binding var group: String
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Save to archive").font(.headline)
            Text("Group").font(.caption).foregroundStyle(.secondary)
            if !store.archiveGroups.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(store.archiveGroups, id: \.self) { g in
                        Button { group = g } label: {
                            Text(g).font(.caption).lineLimit(1).fixedSize()
                                .padding(.horizontal, 10).padding(.vertical, 3)
                                .foregroundStyle(group == g ? Color.white : Color.primary)
                                .background(group == g ? Color.accentColor : Color.clear, in: Capsule())
                                .overlay(Capsule().stroke(group == g ? Color.accentColor : Color.secondary.opacity(0.4)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            TextField("Group, e.g. DPDP for small business", text: $group)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text("Keeps the article, its teaser, references and criteria. The card stays in Write.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(group.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 360)
    }
}

/// Write → Archive: saved articles grouped by kind, with restore, reuse, copy and delete.
struct ArchiveView: View {
    @ObservedObject var store: AppStateStore
    /// Called after Restore or New article like this, to switch back to the plan.
    let backToPlan: () -> Void
    @State private var query = ""
    @State private var pendingDelete: ArchivedArticle?
    @State private var renaming: String?
    @State private var newName = ""

    private let columns = [GridItem(.adaptive(minimum: 300), spacing: 10, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Search archive…", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
            let groups = store.archiveByGroup(matching: query)
            if groups.isEmpty {
                Text(store.articleArchive.isEmpty
                     ? "Nothing archived yet. Click 🗄 Archive on an article card to keep a copy here."
                     : "No archived article matches “\(query)”.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 24)
            }
            ForEach(groups, id: \.group) { g in
                VStack(alignment: .leading, spacing: 6) {
                    groupHeader(g.group, count: g.items.count)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                        ForEach(g.items) { item in card(item) }
                    }
                }
            }
        }
        .confirmationDialog("Delete this archived article?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let d = pendingDelete { store.deleteArchived(d.id) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete.map { "“\($0.article.title)” is removed from the archive. Posts already scheduled are not affected." } ?? "")
        }
    }

    @ViewBuilder
    private func groupHeader(_ group: String, count: Int) -> some View {
        if renaming == group {
            HStack {
                TextField("Group name", text: $newName).textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    .onSubmit { store.renameArchiveGroup(group, to: newName); renaming = nil }
                Button("Save") { store.renameArchiveGroup(group, to: newName); renaming = nil }
                Button("Cancel") { renaming = nil }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group).font(.headline)
                Text("\(count) article\(count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                Button("Rename") { newName = group; renaming = group }.buttonStyle(.link).font(.caption)
            }
        }
    }

    private func card(_ a: ArchivedArticle) -> some View {
        AppCard(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(a.accountLabel) · Article · saved \(a.savedAt.formatted(.dateTime.month(.abbreviated).day()))")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Text(a.article.title).font(.callout.bold()).lineLimit(2)
                Text("\(a.article.wordCount.formatted()) words · \(a.article.citedReferences.count) reference\(a.article.citedReferences.count == 1 ? "" : "s")")
                    .font(.caption2).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("Restore to Write") { store.restoreArchived(a.id); backToPlan() }
                    Button("New article like this") { if store.newArticleLike(a.id) { backToPlan() } }
                        .disabled(!store.plan.rows.isEmpty)
                        .help(store.plan.rows.isEmpty ? "Same topic, criteria and account; a new article" : "Clear the plan first")
                    Button("Copy") {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(ArticleHTML.html(a.article.fullMarkdown), forType: .html)
                        pb.setString(a.article.fullMarkdown, forType: .string)
                        store.statusMessage = "Copied “\(a.article.title)”."
                    }
                    Spacer()
                    Button("Delete") { pendingDelete = a }.foregroundStyle(.secondary)
                }
                .buttonStyle(.link).font(.caption)
                .padding(.top, 4)
            }
        }
    }
}
