import SwiftUI
import XRepMacCore

/// Write as a plan board: set up in the top bar, the plan fills in below. One button, always at the
/// end of the bar, names the next step (Suggest angles → Write drafts → Schedule all). Each row is
/// one post and moves Angle → Draft → Scheduled in place. Posts are written from the topic and the
/// account's bio and voice, never from repo work. Nothing posts without Schedule.
struct StudioView: View {
    @ObservedObject var store: AppStateStore
    @State private var busy = false
    /// "plan" or "archive".
    @State private var tab = "plan"
    @State private var showingGuide = false

    private var styleGuide: ChoiceGuide {
        if store.plan.article != nil { return PostFormat.articleGuide }
        return store.plan.style?.guide ?? PostFormat.mixedGuide
    }

    private var plan: Binding<WritePlan> { $store.plan }

    /// Pinned at the top: the steps and what the plan is. Pinned at the bottom: the plan's buttons.
    /// Only the cards scroll.
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                PageHeader("Write", subtitle: "Turn a topic into dated angles, drafts, and scheduled posts") {
                    Picker("", selection: $tab) {
                        Text("Plan").tag("plan")
                        Text("Archive (\(store.articleArchive.count))").tag("archive")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                if tab == "plan" {
                VStack(alignment: .leading, spacing: 10) {
                    steps
                    if !store.plan.rows.isEmpty {
                        summaryLine
                    } else if let interview = store.plan.interview {
                        InterviewPanel(store: store, interview: interview)
                    } else {
                        setup
                    }
                }
                .padding(12)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 10)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if tab == "plan", store.plan.rows.isEmpty, let done = store.plan.justScheduled, !done.isEmpty {
                justScheduledLine(done)
                    .padding(.horizontal, 20).padding(.bottom, 10)
                    .frame(maxWidth: 1100, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if tab == "archive" {
                    ArchiveView(store: store) { tab = "plan" }
                } else if store.plan.rows.isEmpty {
                    Text(emptyText)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 24)
                } else {
                    // One card per row, bounded to a comfortable reading width.
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(store.openPlanRows) { row in
                            PlanCard(store: store, row: row, showAccount: true, busy: $busy)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            }
            if tab == "plan", !store.plan.rows.isEmpty {
                Divider()
                actionBar
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.bar)
            }
        }
        .onAppear {
            // A plan draft scheduled from Review & Send also finishes the plan.
            store.finishPlanIfAllScheduled()
            if store.plan.accountIds.isEmpty, let first = store.accounts.first(where: { $0.platform == .x }) ?? store.accounts.first {
                store.plan.accountIds = [first.id]
            }
        }
    }

    // MARK: top bar

    private var steps: some View {
        let stage = store.planStage()
        let interview = store.plan.rows.isEmpty ? store.plan.interview : nil
        let first = interview == nil ? "Plan" : "Interview"
        return HStack(spacing: 6) {
            ForEach([(1, first), (2, "Angles"), (3, "Drafts"), (4, "Schedule")], id: \.0) { n, name in
                let summarized = interview?.isSummarized == true
                let done = stage.rawValue > n || (summarized && n == 1)
                let now = (stage.rawValue == n && !(summarized && n == 1)) || (stage == .schedule && n == 4) || (summarized && n == 2)
                Text("\(n) \(name)\(done && !now ? " ✓" : "")")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .foregroundStyle(now ? Color.accentColor : done ? Color.green : Color.secondary)
                    .overlay(Capsule().stroke(now ? Color.accentColor : done ? Color.green : Color.secondary.opacity(0.4)))
            }
            Spacer()
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("What is it about? e.g. DPDP is coming in. Will people take privacy seriously?", text: plan.topic, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
                .onChange(of: store.plan.topic) { store.savePlan() }

            FlowLayout(spacing: 6, lineSpacing: 6) {
                Text("Who posts").font(.caption).foregroundStyle(.secondary)
                ForEach(store.accounts) { acc in
                    chip(acc.label, on: store.plan.accountIds.contains(acc.id)) {
                        if let i = store.plan.accountIds.firstIndex(of: acc.id) { store.plan.accountIds.remove(at: i) } else { store.plan.accountIds.append(acc.id) }
                        store.savePlan()
                    }
                }
                Button("+ Add account") { NotificationCenter.default.post(name: .xrepOpenSettings, object: 0) }
                    .buttonStyle(.link).font(.caption)
            }

            if store.plan.article == nil {
            FlowLayout(spacing: 6, lineSpacing: 6) {
                Text("How many").font(.caption).foregroundStyle(.secondary)
                ForEach([(1, "1 post"), (7, "7 days"), (10, "10 days"), (20, "20 days"), (30, "30 days")], id: \.0) { days, name in
                    chip(name, on: store.plan.days == days) { store.plan.days = days; store.savePlan() }
                }
                Text("at").font(.caption).foregroundStyle(.secondary)
                TextField("account's times", text: Binding(
                    get: { store.plan.times.joined(separator: ", ") },
                    set: { store.plan.times = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }; store.savePlan() }
                ))
                .frame(minWidth: 90, maxWidth: 140).textFieldStyle(.roundedBorder).font(.caption)
            }
            }

            HStack(alignment: .top, spacing: 12) {
                if store.plan.article == nil {
                    GuidedPicker(
                        title: "1 · Where ideas come from",
                        current: store.plan.source.guide,
                        options: AngleSource.allCases.map { ($0.rawValue, $0.guide) }
                    ) { id in
                        if let s = AngleSource(rawValue: id) { store.plan.source = s; store.savePlan() }
                    }
                }
                GuidedPicker(
                    title: store.plan.article == nil ? "2 · How the post is shaped" : "Style",
                    current: styleGuide,
                    options: [("mixed", PostFormat.mixedGuide)] + PostFormat.allCases.map { ($0.rawValue, $0.guide) } + [("article", PostFormat.articleGuide)]
                ) { styleChoice.wrappedValue = $0 }
            }

            HStack(spacing: 10) {
                if store.plan.rows.isEmpty, !store.plan.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Clear topic") { store.clearTopic() }
                        .buttonStyle(.link)
                        .disabled(busy)
                        .help("Empty the topic box to start fresh. Accounts and style stay.")
                }
                Button("Which should I pick?") { showingGuide = true }
                    .buttonStyle(.link)
                    .sheet(isPresented: $showingGuide) {
                        VStack(spacing: 0) {
                            WriteGuideSheet()
                            Divider()
                            HStack { Spacer(); Button("Done") { showingGuide = false }.keyboardShortcut(.defaultAction) }.padding(10)
                        }
                    }
                Spacer(minLength: 0)
                let noTopic = store.plan.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if store.plan.article != nil {
                    Button(busy ? "Drafting…" : "Draft article\(selected.count > 1 ? "s" : "") →") { run { await store.draftArticle() } }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                        .disabled(busy || store.plan.accountIds.isEmpty || noTopic)
                } else {
                    Button("🎙 Interview me") { Task { await store.startInterview() } }
                        .fixedSize()
                        .disabled(busy || store.interviewBusy || store.plan.accountIds.isEmpty)
                        .help("Claude asks up to \(AppStateStore.interviewMaxQuestions) short questions about one real moment · Haiku · about 1¢")
                    Button(busy ? "Suggesting…" : "Suggest \(plannedCount) angle\(plannedCount == 1 ? "" : "s") →") { run { await store.suggestAngles() } }
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                        .disabled(busy || store.plan.accountIds.isEmpty || noTopic)
                }
            }
            .font(.caption)

            if store.plan.article != nil {
                ArticleCriteriaBox(store: store)
            } else {
                ForEach(countLines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                Text("Interview me: Claude asks up to \(AppStateStore.interviewMaxQuestions) short questions about one real moment · Haiku · about 1¢")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(voiceLine).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private var summaryLine: some View {
        let scheduled = store.plan.rows.filter { store.rowStatus($0) == .scheduled }.count
        let left = store.plan.rows.count - scheduled
        let tail = scheduled == 0 ? "" : " · \(scheduled) scheduled (in Scheduled) · \(left) left here"
        return Text("\(accountNames) · \(store.plan.rows.count) post\(store.plan.rows.count == 1 ? "" : "s") · \(store.plan.source.label)\(tail)")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    /// After a finished plan: what was scheduled, and the way to it.
    private func justScheduledLine(_ items: [String]) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text(items.count == 1 ? "Scheduled: \(items[0])" : "Scheduled \(items.count) posts, first \(items[0])")
                .font(.callout)
                .lineLimit(1)
            Spacer()
            Button("Open in Scheduled →") { NotificationCenter.default.post(name: .xrepOpenScheduled, object: nil) }
                .buttonStyle(.link)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.green.opacity(0.4)))
    }

    /// The fixed bar at the bottom: Clear plan on the left, the next step on the right.
    private var actionBar: some View {
        let stage = store.planStage()
        let toWrite = store.plan.rows.filter { $0.draftId == nil }.count
        let toSchedule = store.plan.rows.filter { store.rowStatus($0) == .draft }.count
        return HStack(spacing: 8) {
            Button("Clear plan") { store.clearPlan() }.disabled(busy)
            Spacer()
            if stage == .angles {
                Button("↻ New angles") { run { await store.suggestAngles() } }.disabled(busy)
                Button(busy ? "Writing…" : "Write \(toWrite) draft\(toWrite == 1 ? "" : "s") →") { run { await store.writePlanDrafts() } }
                    .buttonStyle(.borderedProminent).disabled(busy)
            } else if stage == .schedule {
                Button(busy ? "Scheduling…" : "Schedule all \(toSchedule) on Zernio →") { run { await store.schedulePlan() } }
                    .buttonStyle(.borderedProminent).disabled(busy)
            } else {
                Text("All scheduled ✓").font(.caption.bold()).foregroundStyle(.green)
            }
        }
    }

    // MARK: helpers

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 3)
                .foregroundStyle(on ? Color.white : Color.primary)
                .background(on ? Color.accentColor : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(on ? Color.accentColor : Color.secondary.opacity(0.4)))
        }
        .buttonStyle(.plain)
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task {
            await work()
            busy = false
        }
    }

    private var selected: [SocialAccountProfile] { store.accounts.filter { store.plan.accountIds.contains($0.id) } }

    private var accountNames: String { selected.map(\.label).joined(separator: " + ") }

    /// Posts per account per plan: days × times a day (1 for a single post).
    private var plannedCount: Int {
        guard store.plan.days > 1 else { return max(1, selected.count) }
        return selected.reduce(0) { total, acc in
            total + store.plan.days * max(1, (store.plan.times.isEmpty ? acc.draftTimes : store.plan.times).count)
        }
    }

    /// How the angle count is made, one line per ticked account: "X · Personal: 7 days × 2 a day (10:00, 20:00) = 14".
    private var countLines: [String] {
        guard store.plan.days > 1 else { return [] }
        return selected.map { acc in
            let times = store.plan.times.isEmpty ? acc.draftTimes : store.plan.times
            let n = max(1, times.count)
            let source = store.plan.times.isEmpty ? "" : ", this plan's times"
            return "\(acc.label): \(store.plan.days) days × \(n) a day (\(times.joined(separator: ", "))\(source)) = \(store.plan.days * n)"
        }
    }

    private var voiceLine: String {
        guard !selected.isEmpty else { return "Tick the account(s) that should post." }
        let voices = selected.map { acc in
            let voice = acc.personaPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(acc.label)\(voice.isEmpty ? " (no voice set)" : ": \(voice.prefix(70))\(voice.count > 70 ? "…" : "")")"
        }
        return "Writes as " + voices.joined(separator: " · ") + ". Your topic only; repo work is not used."
    }

    /// The Style picker's value: a post style, Mixed, or Article (which sets the article criteria).
    private var styleChoice: Binding<String> {
        Binding(
            get: { store.plan.article != nil ? "article" : (store.plan.style?.rawValue ?? "mixed") },
            set: { value in
                if value == "article" {
                    if store.plan.article == nil { store.plan.article = ArticleCriteria() }
                } else {
                    store.plan.article = nil
                    store.plan.style = PostFormat(rawValue: value)
                }
                store.savePlan()
            }
        )
    }

    private var emptyText: String {
        if store.plan.article != nil {
            return "One article per ticked account appears here, with its references and a teaser post."
        }
        if store.plan.days <= 1 { return "One row appears here. Suggest an angle, then write and schedule it." }
        return "\(plannedCount) dated rows appear here, one per post. Suggest angles to fill them."
    }
}
