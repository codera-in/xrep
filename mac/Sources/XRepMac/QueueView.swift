import AppKit
import SwiftUI
import XRepMacCore

/// Review & Send: drafts. Edit in place, set Post at, then Schedule on Zernio as that account.
/// Nothing is posted without the owner's click.
struct QueueView: View {
    @ObservedObject var store: AppStateStore
    @State private var drafting = false
    @State private var redrafting: Set<String> = []
    @State private var scheduling = false
    @State private var imageBusy = false
    /// The draft whose Post at chooser is open, and the time being chosen.
    @State private var timeDraftId: String?
    @State private var timeChoice = Date()
    @State private var pendingDiscard: QueuedPostDraft?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeader("Review & Send", subtitle: "Edit drafts, pick a post time, and schedule to Zernio")
                banner

                Picker("", selection: $store.reviewTab) {
                    ForEach(ReviewTab.allCases) { t in
                        Text("\(t.title)  \(store.count(t))").tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                switch store.reviewTab {
                case .toReview:
                    if store.draftsToReview.isEmpty {
                        AppCard {
                            Text("No drafts waiting. Daily drafts arrive at 08:00 for each account with daily drafts on (Settings → Accounts).")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach($store.drafts) { $draft in
                            if draft.approved != true { draftCard($draft) }
                        }
                    }
                case .scheduled:
                    scheduledList
                case .sent:
                    jobsList
                }
            }
            .padding(20)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .confirmationDialog(
            "Discard this draft?",
            isPresented: Binding(get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } }),
            titleVisibility: .visible
        ) {
            Button("Discard Draft", role: .destructive) {
                if let d = pendingDiscard { discard(d) }
                pendingDiscard = nil
            }
            Button("Cancel", role: .cancel) { pendingDiscard = nil }
        } message: {
            Text("This removes the draft text permanently.")
        }
    }

    private var scheduledList: some View {
        let rows = store.scheduledRows
        return AppCard {
            VStack(alignment: .leading, spacing: 8) {
                if rows.isEmpty {
                    Text("Nothing scheduled. Schedule a draft in To review and it waits here until it posts.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    if i > 0 { Divider() }
                    HStack(spacing: 10) {
                        Text(row.accountLabel).font(.caption.bold())
                        Text(row.text.prefix(90)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text(row.at.map { whenText(max($0, Date())) } ?? "when Chrome picks it up")
                            .font(.caption.bold()).foregroundStyle(.orange)
                        if let id = row.draftId {
                            Button("Undo") { Task { await store.undoApprove(id) } }.controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private var banner: some View {
        let count = store.draftsToReview.count
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(count) draft\(count == 1 ? "" : "s") to review")
                    .font(.headline)
                Text("Edit the text, set Post at, then Schedule. Zernio posts it at that time, even if the Mac is off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            let ready = store.drafts.filter { $0.approved != true && $0.scheduledFor != nil && store.postsViaZernio($0) }.count
            if ready > 1 {
                Button(scheduling ? "Scheduling…" : "Schedule all \(ready) on Zernio") {
                    scheduling = true
                    Task {
                        await store.scheduleAll()
                        scheduling = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(scheduling)
            }
            Button(drafting ? "Drafting…" : "Draft more now") {
                drafting = true
                Task {
                    let made = await store.makeDailyDrafts(force: true)
                    if made == 0 { store.statusMessage = "No drafts made. See Logs for why." }
                    drafting = false
                }
            }
            .disabled(drafting)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func draftCard(_ draft: Binding<QueuedPostDraft>) -> some View {
        let d = draft.wrappedValue
        let approved = d.approved == true
        let sending = store.scheduling.contains(d.id)
        AppCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    PlatformChip(label: store.currentLabel(d), platform: d.platform)
                    Text(d.title).font(.headline)
                    Spacer()
                    Text("from \(d.sourceSummary)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    AddImageMenu(store: store, draftId: d.id, busy: $imageBusy)
                }

                DraftImagePreview(store: store, draftId: d.id, busy: $imageBusy)

                TextEditor(text: draft.postText)
                    .font(.body)
                    .frame(minHeight: 100)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    .disabled(approved)
                    .onChange(of: d.postText) { store.saveDrafts() }

                if !approved {
                    // When it goes out. Untouched, it posts as soon as it is scheduled.
                    HStack(spacing: 8) {
                        Text("Post at").font(.caption)
                        Button {
                            timeChoice = d.scheduledFor.map { max($0, Date()) } ?? store.nextFreeSlot(accountId: d.accountId)
                            timeDraftId = d.id
                        } label: {
                            Label(d.scheduledFor.map(whenText) ?? "Choose a time", systemImage: "calendar").font(.caption)
                        }
                        .popover(isPresented: Binding(get: { timeDraftId == d.id }, set: { if !$0 { timeDraftId = nil } }),
                                 arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 10) {
                                PostTimeChooser(selection: $timeChoice,
                                                postTimes: store.accounts.first { $0.id == d.accountId }?.draftTimes ?? [])
                                HStack {
                                    Spacer()
                                    Button("Cancel") { timeDraftId = nil }
                                    Button(saveTimeLabel(timeChoice)) {
                                        draft.wrappedValue.scheduledFor = timeChoice
                                        store.pickTimeNotes[d.id] = nil
                                        store.saveDrafts()
                                        timeDraftId = nil
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(timeChoice <= Date())
                                }
                            }
                            .padding(14)
                            .frame(width: 520)
                        }
                        Button {
                            Task { await store.pickTime(d.id) }
                        } label: {
                            if store.pickingTime.contains(d.id) {
                                HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Asking Zernio…") }
                            } else {
                                Text("Pick a time for me")
                            }
                        }
                        .font(.caption)
                        .disabled(store.pickingTime.contains(d.id))
                        .help(d.platform == .linkedin
                              ? "The hour your LinkedIn posts get the most engagement (Zernio), else your post times"
                              : "Your next free post time")
                        Spacer()
                    }
                }

                let blocker = store.zernioBlocker(d)
                if let article = d.article {
                    HStack(spacing: 8) {
                        Text("📄 Article: \(article.title) · \(article.wordCount.formatted()) words · the text below is its teaser")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        ArticleCopyButtons(article: article, platform: d.platform).font(.caption)
                    }
                }
                if !approved, d.platform == .linkedin, let blocker {
                    HStack {
                        Text(blocker).font(.caption).foregroundStyle(.orange)
                        Button("Open Settings") { NotificationCenter.default.post(name: .xrepOpenSettings, object: 0) }
                            .buttonStyle(.link).font(.caption)
                    }
                }

                HStack {
                    Text(sending ? "Sending to Zernio…" : statusLine(d)).font(.caption).foregroundStyle(approved ? Color.green : Color.secondary)
                    Spacer()
                    if approved {
                        Button("Undo") { Task { await store.undoApprove(d.id) } }
                    } else {
                        if d.platform == .x {
                            Button(redrafting.contains(d.id) ? "Redrafting…" : "Redraft") {
                                redrafting.insert(d.id)
                                Task {
                                    await store.redraft(d.id)
                                    redrafting.remove(d.id)
                                }
                            }
                            .disabled(redrafting.contains(d.id))
                        }
                        Button("Discard", role: .destructive) { pendingDiscard = d }
                            .disabled(sending)
                        // X without Zernio (or in Dry Run) keeps the Chrome path; LinkedIn only goes through Zernio.
                        Button {
                            Task { await store.approve(d.id) }
                        } label: {
                            if sending {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Scheduling…")
                                }
                            } else {
                                Text(blocker == nil ? "Schedule on Zernio · \(store.currentLabel(d))" : (d.platform == .x ? "Approve" : "Schedule on Zernio · \(store.currentLabel(d))"))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(sending || d.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (d.platform != .x && blocker != nil))
                    }
                }

                if !sending, let error = store.scheduleErrors[d.id] {
                    Text(error)
                        .font(.caption).foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            .opacity(sending ? 0.7 : 1)
            .disabled(sending)
        }
    }

    private func statusLine(_ d: QueuedPostDraft) -> String {
        let chars = "\(d.postText.count) chars"
        let mode = store.isDryRun ? " · Dry Run" : ""
        if d.zernioPostId != nil {
            let at = whenText(d.scheduledFor.map { max($0, Date()) } ?? Date())
            let cost = d.platform == .x ? " · \(ZernioClient.costLabel(for: d.postText))" : ""
            return "Scheduled on Zernio · \(store.currentLabel(d)) · \(at)\(cost)"
        }
        let time = d.scheduledFor.map { $0 > Date() ? "posts \(whenText($0))" : "posts when scheduled" } ?? "posts when scheduled"
        let picked = store.pickTimeNotes[d.id].map { " · \($0)" } ?? ""
        return d.approved == true ? "Approved · \(time)\(mode)" : "\(chars) · \(time)\(picked)\(mode)"
    }

    /// "9:30 AM" today, else "Thu 18 Dec, 9:30 AM".
    private func whenText(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    /// "scheduled 8:00 PM", "posted", "failed"…
    private func statusText(_ job: ExtensionJob) -> String {
        if job.status == .scheduled, let at = job.scheduledFor {
            return "scheduled \(whenText(at))"
        }
        if job.status == .completed && job.viaZernio { return "posted" }
        return job.status.rawValue
    }

    /// "via Zernio · 9:02 AM" under a Zernio row that has not failed.
    private func viaLine(_ job: ExtensionJob) -> String? {
        guard job.viaZernio, job.status != .failed else { return nil }
        guard job.status == .completed, let at = job.updatedAt else { return "via Zernio" }
        return "via Zernio · \(at.formatted(date: .omitted, time: .shortened))"
    }

    /// "Content script timed out on PUBLISH_POST · 10:45 AM"
    private func failedLine(_ job: ExtensionJob) -> String {
        let reason = job.resultMessage?.isEmpty == false ? job.resultMessage! : "No reason was sent back"
        guard let at = job.updatedAt else { return reason }
        return "\(reason) · \(at.formatted(date: .omitted, time: .shortened))"
    }

    private func discard(_ d: QueuedPostDraft) {
        store.drafts.removeAll { $0.id == d.id }
        store.saveDrafts()
    }

    private var jobsList: some View {
        AppCard {
            VStack(alignment: .leading, spacing: 8) {
                if store.sentJobs.isEmpty {
                    Text("Nothing sent yet. Posts appear here once they go out.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.sentJobs.prefix(30).enumerated()), id: \.element.id) { i, job in
                        if i > 0 { Divider() }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(job.accountLabel).font(.caption.bold())
                                Text(job.text.prefix(70)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(statusText(job))
                                    .font(.caption.bold())
                                    .foregroundStyle(job.status == .completed ? Color.green : job.status == .failed ? Color.red : Color.orange)
                                if let link = job.postUrl.flatMap(URL.init(string:)) {
                                    Link(destination: link) {
                                        Image(systemName: "arrow.up.right")
                                    }
                                    .font(.caption.bold())
                                    .accessibilityLabel("Open post")
                                }
                            }
                            if let via = viaLine(job) {
                                Text(via).font(.caption).foregroundStyle(.secondary)
                            }
                            if job.status == .failed {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(failedLine(job))
                                        .font(.caption).foregroundStyle(.red)
                                        .lineLimit(2)
                                        .textSelection(.enabled)
                                    Spacer()
                                    Button("Discard") { Task { await store.discard(job.id) } }
                                        .controlSize(.small)
                                    Button("Retry") { Task { await store.retry(job.id) } }
                                        .controlSize(.small)
                                        .buttonStyle(.borderedProminent)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
