import Foundation

/// The three tabs of Review & Send. Every post appears in exactly one of them.
public enum ReviewTab: String, CaseIterable, Identifiable, Sendable {
    case toReview, scheduled, sent
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .toReview: "To review"
        case .scheduled: "Scheduled"
        case .sent: "Sent"
        }
    }
}

/// A row in the Scheduled tab: a job waiting to go out, or an approved draft that has no job yet
/// (an X post approved for a later time on the Chrome path). `draftId` is set when Undo is possible.
public struct ScheduledRow: Identifiable, Sendable {
    public let id: String
    public let accountLabel: String
    public let text: String
    public let at: Date?
    public let draftId: String?
}

extension AppStateStore {
    /// Drafts not yet scheduled or approved.
    public var draftsToReview: [QueuedPostDraft] { drafts.filter { $0.approved != true } }

    /// Waiting to go out, soonest first. A draft scheduled on Zernio and its job are one row.
    public var scheduledRows: [ScheduledRow] {
        let waiting: Set<ExtensionJobStatus> = [.scheduled, .pending, .dispatched]
        let approved = drafts.filter { $0.approved == true }
        var rows: [ScheduledRow] = jobs.filter { waiting.contains($0.status) }.map { job in
            let draft = job.zernioPostId.flatMap { pid in approved.first { $0.zernioPostId == pid } }
            return ScheduledRow(id: job.id, accountLabel: job.accountLabel, text: job.text,
                                at: job.scheduledFor ?? draft?.scheduledFor, draftId: draft?.id)
        }
        let linked = Set(rows.compactMap(\.draftId))
        for d in approved where !linked.contains(d.id) && d.zernioPostId == nil {
            rows.append(ScheduledRow(id: "draft-\(d.id)", accountLabel: currentLabel(d), text: d.postText,
                                     at: d.scheduledFor, draftId: d.id))
        }
        return rows.sorted { ($0.at ?? .distantFuture) < ($1.at ?? .distantFuture) }
    }

    /// Posted or failed, newest first.
    public var sentJobs: [ExtensionJob] {
        jobs.filter { $0.status == .completed || $0.status == .failed }
            .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
    }

    public func count(_ tab: ReviewTab) -> Int {
        switch tab {
        case .toReview: draftsToReview.count
        case .scheduled: scheduledRows.count
        case .sent: sentJobs.count
        }
    }
}
