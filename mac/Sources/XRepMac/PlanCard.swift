import SwiftUI
import XRepMacCore

/// One post in the plan as a card: its real date and time on top (changeable, also after scheduling,
/// when Zernio moves the post), the angle, and the full post, editable in place until it is scheduled.
struct PlanCard: View {
    @ObservedObject var store: AppStateStore
    let row: PlanRow
    let showAccount: Bool
    @Binding var busy: Bool
    @State private var pickingTime = false
    @State private var pickedTime = Date()
    @State private var suggesting = false
    @State private var suggestNote: String?
    @State private var editingAngle = false
    @State private var confirmingRemove = false

    private var status: AppStateStore.RowStatus { store.rowStatus(row) }
    private var account: SocialAccountProfile? { store.accounts.first { $0.id == row.accountId } }
    private var draftIndex: Int? { row.draftId.flatMap { id in store.drafts.firstIndex { $0.id == id } } }
    private var limit: Int { account?.platform == .x ? 280 : 3000 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                angleLine
                if status == .draft, let id = row.draftId, row.isArticle == true {
                    ArticleCardBody(store: store, row: row, draftId: id, busy: $busy)
                } else {
                    if let id = row.draftId { DraftImagePreview(store: store, draftId: id, busy: $busy) }
                    postBody
                }
                footer
            }
            .padding(12)
        }
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.18)))
        .confirmationDialog("Remove this post from the plan?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(status == .draft ? "Its unscheduled draft will also be removed." : "This removes the row from the current plan.")
        }
    }

    // MARK: header: time, account, style, status

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                pickedTime = store.rowDate(row) ?? store.nextFreeSlot(accountId: row.accountId)
                suggestNote = nil
                pickingTime = true
            } label: {
                Label(timeText, systemImage: "calendar").font(.callout.bold())
            }
            .buttonStyle(.bordered)
            .disabled(status == .gone || busy)
            .help(status == .scheduled ? "Change the time. Zernio moves the post." : "Change the time")
            .popover(isPresented: $pickingTime, arrowEdge: .bottom) { timePicker }

            if showAccount, let account { pill(account.label) }
            pill(row.isArticle == true ? "Article" : row.style.label)
            Spacer(minLength: 4)
            if let id = row.draftId, status == .draft { AddImageMenu(store: store, draftId: id, busy: $busy) }
            statusBadge
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var timeText: String {
        guard let d = store.rowDate(row) else { return "Pick a time" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " · " + d.formatted(date: .omitted, time: .shortened)
    }

    private var timePicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            PostTimeChooser(selection: $pickedTime, postTimes: account?.draftTimes ?? [])
            if let note = suggestNote { Text(note).font(.caption2).foregroundStyle(.secondary) }
            HStack {
                Button(suggesting ? "Asking Zernio…" : "Pick a time for me") {
                    suggesting = true
                    Task {
                        let pick = await store.suggestedTime(accountId: row.accountId, platform: account?.platform ?? .linkedin,
                                                             excluding: row.draftId)
                        pickedTime = pick.at
                        suggestNote = pick.note
                        suggesting = false
                    }
                }
                .buttonStyle(.link).disabled(suggesting)
                if status == .scheduled { Text("Zernio moves the post.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { pickingTime = false }
                Button(saveTimeLabel(pickedTime)) {
                    pickingTime = false
                    let when = pickedTime
                    busy = true
                    Task { await store.setRowTime(row.id, when); busy = false }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pickedTime <= Date())
            }
        }
        .padding(14)
        .frame(width: 520)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch status {
        case .angle: Text("Angle").font(.caption.bold()).foregroundStyle(.secondary)
        case .draft: Text("Draft").font(.caption.bold()).foregroundStyle(.orange)
        case .scheduled: Text("Scheduled ✓").font(.caption.bold()).foregroundStyle(.green)
        case .gone: Text("Posted or removed").font(.caption.bold()).foregroundStyle(.secondary)
        }
    }

    // MARK: angle and post

    @ViewBuilder
    private var angleLine: some View {
        if editingAngle, let i = store.plan.rows.firstIndex(where: { $0.id == row.id }) {
            HStack {
                TextField("Angle", text: $store.plan.rows[i].angle, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { editingAngle = false; store.savePlan() }
                Button("Done") { editingAngle = false; store.savePlan() }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Angle:").font(.caption).foregroundStyle(.secondary)
                Text(row.angle).font(.caption.bold())
                Spacer(minLength: 4)
                if status == .angle {
                    Button { editingAngle = true } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("Edit the angle")
                    .accessibilityLabel("Edit angle")

                    Button { run { await store.redoAngle(row.id) } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("A new angle")
                    .accessibilityLabel("Regenerate angle")
                } else if status == .draft, row.isArticle != true {
                    Button { run { await store.rewriteRow(row.id) } } label: {
                        Label("Rewrite", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.link).font(.caption)
                    .help("Write this post again from the angle")
                }
            }
        }
    }

    @ViewBuilder
    private var postBody: some View {
        if status == .draft, let i = draftIndex {
            TextEditor(text: $store.drafts[i].postText)
                .font(.system(size: 14))
                .frame(minHeight: 220)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                .onChange(of: store.drafts[i].postText) { store.saveDrafts() }
        } else if let text = store.rowText(row) {
            Text(text)
                .font(.system(size: 14))
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        } else {
            Text("The post is written from this angle at Write drafts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let text = store.rowText(row), !(row.isArticle == true && status == .draft) {
                Text("\(text.count.formatted()) / \(limit.formatted()) characters")
                    .font(.caption).foregroundStyle(text.count > limit ? Color.red : Color.secondary)
            }
            if status == .draft { Text("· click the text to edit").font(.caption).foregroundStyle(.secondary) }
            if status == .scheduled { Text("On Zernio · changing the time moves it there").font(.caption).foregroundStyle(.secondary) }
            Spacer()
            switch status {
            case .scheduled:
                Button("Unschedule") { run { await store.unscheduleRow(row.id) } }.buttonStyle(.link).font(.caption)
                    .help("Takes it off Zernio so you can edit it")
            case .gone:
                Button("Remove") { confirmingRemove = true }.buttonStyle(.link).font(.caption)
            default:
                Button("Remove") { confirmingRemove = true }.buttonStyle(.link).font(.caption)
            }
        }
    }

    // MARK: helpers

    private func pill(_ text: String) -> some View {
        Text(text).font(.caption).lineLimit(1).fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 2)
            .overlay(Capsule().stroke(Color.secondary.opacity(0.4)))
            .foregroundStyle(.secondary)
    }

    /// Removes the card and its unscheduled draft.
    private func remove() {
        if status == .draft, let id = row.draftId { store.drafts.removeAll { $0.id == id }; store.saveDrafts() }
        store.plan.rows.removeAll { $0.id == row.id }
        store.savePlan()
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}
