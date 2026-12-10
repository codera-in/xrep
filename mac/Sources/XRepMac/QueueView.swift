import AppKit
import SwiftUI
import XRepMacCore

struct QueueView: View {
    @ObservedObject var store: AppStateStore
    @State private var scheduleDates: [String: Date] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Safe Copilot Mode (0% Anti-Bot Risk): Click Copy & Open to copy the draft to your clipboard and open X / LinkedIn — then paste (⌘V) and post yourself.")
                    .font(.caption)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                Text("Approval Queue (\(store.drafts.count))")
                    .font(.headline)

                if store.drafts.isEmpty {
                    Text("No drafts waiting. Use Hook Lab in Studio to generate isolated X & LinkedIn drafts.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach($store.drafts) { $draft in
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(draft.accountLabel)
                                        .font(.caption.bold())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(draft.platform == .x ? Color.blue.opacity(0.2) : Color.indigo.opacity(0.25))
                                        .clipShape(Capsule())
                                    Text(draft.title)
                                        .font(.headline)
                                    Spacer()
                                    Text("\(draft.format.label) · \(draft.format.driver)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                HStack {
                                    Text("Source: \(draft.sourceSummary)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let scheduled = draft.scheduledFor {
                                        Text("· Scheduled: \(scheduled.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption.bold())
                                            .foregroundStyle(Color.green)
                                    }
                                }

                                TextEditor(text: $draft.postText)
                                    .font(.body)
                                    .frame(minHeight: 110)
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                                HStack {
                                    Text("\(draft.postText.count) chars · \(store.config.dryRun ? "Dry Run" : "Live")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    DatePicker(
                                        "",
                                        selection: Binding(
                                            get: { scheduleDates[draft.id] ?? draft.scheduledFor ?? Date().addingTimeInterval(3600) },
                                            set: { scheduleDates[draft.id] = $0 }
                                        ),
                                        displayedComponents: [.date, .hourAndMinute]
                                    )
                                    .labelsHidden()

                                    Button(draft.scheduledFor == nil ? "Schedule" : "Reschedule") {
                                        let chosen = scheduleDates[draft.id] ?? Date().addingTimeInterval(3600)
                                        draft.scheduledFor = chosen
                                        store.saveDrafts()
                                        store.statusMessage = "Scheduled \(draft.accountLabel) for \(chosen.formatted(date: .abbreviated, time: .shortened))"
                                    }

                                    Button("Discard", role: .destructive) {
                                        store.drafts.removeAll { $0.id == draft.id }
                                        store.saveDrafts()
                                    }
                                    Button("Copy Only") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(draft.postText, forType: .string)
                                        store.statusMessage = "Copied '\(draft.title)' to clipboard"
                                    }
                                    Button("Copy & Open \(draft.platform.label)") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(draft.postText, forType: .string)
                                        let urlStr = draft.targetUrl?.isEmpty == false
                                            ? draft.targetUrl!
                                            : (draft.platform == .linkedin ? "https://www.linkedin.com/feed/" : "https://x.com/compose/post")
                                        if let url = URL(string: urlStr) {
                                            NSWorkspace.shared.open(url)
                                        }
                                        store.markDraftOpenedManually(draft)
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .padding(6)
                        }
                    }
                }

                Divider()

                Text("Browser Execution Jobs (\(store.jobs.count))")
                    .font(.headline)

                if store.jobs.isEmpty {
                    Text("No jobs dispatched yet. Chrome extension polls GET /jobs/pending on 127.0.0.1:\(store.config.bridgePort).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.jobs.prefix(15)) { job in
                        HStack {
                            Text(job.accountLabel)
                                .font(.caption.bold())
                            Text(job.action.rawValue)
                                .font(.caption)
                            Text(job.text.prefix(70))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(job.status.rawValue)
                                .font(.caption.bold())
                                .foregroundStyle(job.status == .completed ? Color.green : job.status == .failed ? Color.red : Color.orange)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .padding(16)
        }
    }
}
