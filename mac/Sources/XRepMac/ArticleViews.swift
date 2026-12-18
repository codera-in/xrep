import AppKit
import SwiftUI
import UniformTypeIdentifiers
import XRepMacCore

/// Write → Style: Article. Length, reader, what to cover, and where references come from.
struct ArticleCriteriaBox: View {
    @ObservedObject var store: AppStateStore

    private var criteria: Binding<ArticleCriteria> {
        Binding(get: { store.plan.article ?? ArticleCriteria() },
                set: { store.plan.article = $0; store.savePlan() })
    }

    private var onlyLinks: Bool { !criteria.wrappedValue.useWeb && !criteria.wrappedValue.useBookmarks }
    private var hasExa: Bool { store.hasSecret(KeyChecks.exaKeyName) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6, lineSpacing: 6) {
                Text("Length").font(.caption).foregroundStyle(.secondary)
                ForEach(ArticleCriteria.lengths, id: \.self) { n in
                    chip("~\(n.formatted()) words", on: criteria.wrappedValue.words == n) { criteria.wrappedValue.words = n }
                }
                Text("References from").font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
                chip("Web search (Exa)", on: criteria.wrappedValue.useWeb) { criteria.wrappedValue.useWeb.toggle() }
                    .help(hasExa ? "One Exa search on the topic · about 1¢" : "No Exa key saved: add one in Settings → Keys & folders")
                chip("My bookmarks", on: criteria.wrappedValue.useBookmarks) { criteria.wrappedValue.useBookmarks.toggle() }
                chip("Only links I paste", on: onlyLinks) {
                    criteria.wrappedValue.useWeb = false
                    criteria.wrappedValue.useBookmarks = false
                }
            }
            TextField("Reader, e.g. Clinic owners, non-technical", text: criteria.reader)
                .textFieldStyle(.roundedBorder).font(.caption)
            HStack(alignment: .top, spacing: 8) {
                labeledEditor("Must cover (one per line)", text: criteria.mustCover)
                labeledEditor("Links to cite (optional, one per line)", text: criteria.links)
            }
            Text(costLine).font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private var costLine: String {
        var parts = ["Claude Sonnet writes it · about 5–10¢ an article"]
        if criteria.wrappedValue.useWeb { parts.append(hasExa ? "plus about 1¢ for the web search" : "web search skipped: no Exa key") }
        parts.append("every fact must cite a reference, and none is made up · simple words")
        return parts.joined(separator: " · ")
    }

    private func labeledEditor(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextEditor(text: text)
                .font(.caption)
                .frame(minHeight: 54, maxHeight: 90)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
        }
        .frame(maxWidth: .infinity)
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption).lineLimit(1).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 3)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(on ? Color.accentColor : Color.secondary.opacity(0.4)))
        }
        .buttonStyle(.plain)
    }
}

/// The article inside a plan card: the formatted article on the left; criteria check, references
/// and the teaser post on the right; copy and save actions below.
struct ArticleCardBody: View {
    @ObservedObject var store: AppStateStore
    let row: PlanRow
    let draftId: String
    @Binding var busy: Bool
    @State private var editing = false
    @State private var showUnsourced = false
    @State private var archiving = false
    @State private var archiveGroup = ""

    private var index: Int? { store.drafts.firstIndex { $0.id == draftId } }
    private var limit: Int { store.drafts.first { $0.id == draftId }?.platform == .x ? 25_000 : 3000 }

    var body: some View {
        if let i = index, let article = store.drafts[i].article {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    Group {
                        if editing {
                            TextEditor(text: Binding(
                                get: { store.drafts[i].article?.body ?? "" },
                                set: { store.drafts[i].article?.body = $0; store.saveDrafts() }
                            ))
                            .font(.system(size: 13, design: .monospaced))
                        } else {
                            ScrollView { ArticleDocView(article: article).padding(16) }
                        }
                    }
                    .frame(minHeight: 320, maxHeight: 460)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                    .frame(maxWidth: .infinity)

                    // Same height as the article; the side column scrolls on its own.
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            checksBox(article)
                            referencesBox(article)
                            teaserBox(i)
                        }
                    }
                    .frame(width: 320)
                    .frame(minHeight: 320, maxHeight: 460)
                }
                actions(article)
            }
        }
    }

    private func checksBox(_ a: ArticleDraft) -> some View {
        let met = a.checks.filter(\.met).count
        return sideBox("Criteria check · \(met) of \(a.checks.count) met") {
            // One line per check; the details are on hover.
            ForEach(Array(a.checks.enumerated()), id: \.offset) { _, c in
                Text("\(c.met ? "✓" : "!") \(c.criterion)")
                    .font(.caption).foregroundStyle(c.met ? Color.green : Color.orange)
                    .lineLimit(1).truncationMode(.tail)
                    .help(c.note.isEmpty ? c.criterion : "\(c.criterion)\n\n\(c.note)")
            }
            if !a.unsourced.isEmpty {
                DisclosureGroup(isExpanded: $showUnsourced) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(a.unsourced, id: \.self) { s in
                            VStack(alignment: .leading, spacing: 1) {
                                Text("“\(s)”").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                HStack(spacing: 10) {
                                    Button("Remove") { store.resolveUnsourced(draftId: draftId, sentence: s, remove: true) }
                                    Button("Keep") { store.resolveUnsourced(draftId: draftId, sentence: s, remove: false) }
                                }
                                .buttonStyle(.link).font(.caption)
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text("! \(a.unsourced.count) sentence\(a.unsourced.count == 1 ? " has" : "s have") no reference")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if !ArticleService.problems(a).isEmpty {
                Button("↻ Rewrite to fix these") { run { await store.rewriteArticle(row.id, fix: true) } }
                    .buttonStyle(.link).font(.caption).disabled(busy)
            }
        }
    }

    private func referencesBox(_ a: ArticleDraft) -> some View {
        let cited = a.citedReferences
        return sideBox("References (\(cited.count) cited of \(a.references.count))") {
            if a.references.isEmpty {
                Text("No sources were found, so the article is written as opinion and advice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(cited) { r in referenceLine(r) }
            let unused = a.references.filter { !cited.contains($0) }
            if !unused.isEmpty {
                DisclosureGroup("Found but not used (\(unused.count))") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(unused) { r in referenceLine(r) }
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
            }
            if a.references.contains(where: { $0.origin == "web search" }) {
                Text("Searched the web for: “\(ArticleService.searchQuery(store.plan.topic))”")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private func referenceLine(_ r: ArticleReference) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let url = URL(string: r.url) {
                Link("[\(r.n)] \(r.title)", destination: url).font(.caption).lineLimit(2).help(r.url)
            } else {
                Text("[\(r.n)] \(r.title)").font(.caption).lineLimit(2)
            }
            Text(r.origin).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func teaserBox(_ i: Int) -> some View {
        let text = store.drafts[i].postText
        return sideBox("Teaser post · \(text.count.formatted()) / \(limit.formatted())") {
            TextEditor(text: $store.drafts[i].postText)
                .font(.caption)
                .frame(minHeight: 90, maxHeight: 150)
                .onChange(of: store.drafts[i].postText) { store.saveDrafts() }
            Text("This is what Schedule posts. Add the article's link once it is published.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func actions(_ a: ArticleDraft) -> some View {
        HStack(spacing: 8) {
            Button(editing ? "Done editing" : "✎ Edit") { editing.toggle() }
            Button("↻ Rewrite") { run { await store.rewriteArticle(row.id, fix: false) } }.disabled(busy)
            ArticleCopyButtons(article: a, platform: store.drafts.first { $0.id == draftId }?.platform ?? .linkedin)
            Button("🗄 Archive") {
                archiveGroup = store.suggestedArchiveGroup(topic: store.plan.topic)
                archiving = true
            }
            .popover(isPresented: $archiving, arrowEdge: .bottom) {
                ArchiveSavePopover(store: store, group: $archiveGroup) {
                    store.archiveArticle(draftId: draftId, group: archiveGroup)
                    archiving = false
                } cancel: { archiving = false }
            }
            Spacer()
            Text("\(a.wordCount.formatted()) words · \(a.minutes) min read").font(.caption).foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    private func sideBox<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.bold())
            content()
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}

/// Copy as rich text (for LinkedIn's or X's article editor), copy as Markdown, save a .md file.
struct ArticleCopyButtons: View {
    let article: ArticleDraft
    let platform: SocialPlatform
    @State private var copied: String?

    var body: some View {
        HStack(spacing: 8) {
            Button(copied == "rich" ? "Copied ✓" : "Copy for \(platform == .x ? "X" : "LinkedIn") article") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(ArticleHTML.html(article.fullMarkdown), forType: .html)
                pb.setString(article.fullMarkdown, forType: .string)
                flash("rich")
            }
            .help("Rich text: headings, lists and links survive the paste into the article editor")
            Button(copied == "md" ? "Copied ✓" : "Copy as Markdown") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(article.fullMarkdown, forType: .string)
                flash("md")
            }
            Button("Save .md…") { save() }
        }
    }

    private func flash(_ which: String) {
        copied = which
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copied == which { copied = nil } }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = article.title
            .replacingOccurrences(of: #"[^A-Za-z0-9 _-]"#, with: "", options: .regularExpression)
            .prefix(60).trimmingCharacters(in: .whitespaces) + ".md"
        if panel.runModal() == .OK, let url = panel.url {
            try? article.fullMarkdown.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// The article as a reader sees it: title, subtitle, headings, lists and paragraphs, then references.
struct ArticleDocView: View {
    let article: ArticleDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(article.title).font(.title2.bold()).textSelection(.enabled)
            if !article.subtitle.isEmpty {
                Text(article.subtitle).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(Self.blocks(article.linkedBody).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
            let refs = article.citedReferences
            if !refs.isEmpty {
                Text("References").font(.headline).padding(.top, 8)
                ForEach(refs) { r in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(r.n).").font(.caption)
                        if let url = URL(string: r.url) {
                            Link(r.title, destination: url).font(.caption).help(r.url)
                        } else {
                            Text(r.title).font(.caption)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    enum Block { case heading(Int, String), bullet(String), step(String, String), para(String) }

    static func blocks(_ md: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() { if !para.isEmpty { out.append(.para(para.joined(separator: " "))); para = [] } }
        for raw in md.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if let m = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush(); out.append(.heading(line[m].filter { $0 == "#" }.count, String(line[m.upperBound...])))
            } else if let m = line.range(of: #"^[-*•]\s+"#, options: .regularExpression) {
                flush(); out.append(.bullet(String(line[m.upperBound...])))
            } else if let m = line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                flush(); out.append(.step(String(line[m]).trimmingCharacters(in: .whitespaces), String(line[m.upperBound...])))
            } else {
                para.append(line)
            }
        }
        flush()
        return out
    }

    @ViewBuilder
    private func blockView(_ b: Block) -> some View {
        switch b {
        case .heading(let level, let text):
            Text(inline(text)).font(level <= 2 ? .title3.bold() : .headline).padding(.top, 6)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); Text(inline(text)) }.font(.body)
        case .step(let n, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) { Text(n).bold(); Text(inline(text)) }.font(.body)
        case .para(let text):
            Text(inline(text)).font(.body).lineSpacing(3)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}
