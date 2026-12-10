import SwiftUI
import XRepMacCore

struct GrowthView: View {
    @ObservedObject var store: AppStateStore
    @State private var selectedAccountId: String = "all"
    @State private var selectedRange: String = "7d"
    @State private var selectedJobFilter: String = "all"
    @State private var selectedDay: String = "Today"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox {
                    HStack(spacing: 12) {
                        Picker("Account", selection: $selectedAccountId) {
                            Text("All Accounts (\(store.accounts.count))").tag("all")
                            ForEach(store.accounts) { acc in
                                Text(acc.label).tag(acc.id)
                            }
                        }
                        Picker("Range", selection: $selectedRange) {
                            Text("Today").tag("today")
                            Text("Last 7 Days").tag("7d")
                            Text("Last 30 Days").tag("30d")
                        }
                        Picker("Action", selection: $selectedJobFilter) {
                            Text("All Actions").tag("all")
                            Text("Completed").tag("completed")
                            Text("Failed").tag("failed")
                        }
                    }
                    .padding(4)
                }

                GroupBox("Growth Story (\(selectedAccountLabel) · \(selectedRange == "today" ? "Today" : selectedRange == "30d" ? "Last 30 Days" : "Last 7 Days"))") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            metricBox(title: "Posts Sent Today", value: "\(filteredPostsToday)", sub: "Across \(filteredAccounts.count) account(s)")
                            metricBox(title: "Scheduled Drafts", value: "\(filteredScheduledCount)", sub: "Waiting in Queue")
                            metricBox(title: "API Cost Today", value: String(format: "$%.2f", store.usage.totalUsdToday), sub: String(format: "$%.2f / 30d", store.usage.totalUsd30d))
                        }

                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("What's Working")
                                    .font(.caption.bold())
                                    .foregroundStyle(Color.green)
                                Text("• Passive GraphQL/Voyager capture avoids extra profile visits.")
                                    .font(.caption)
                                Text("• Account-isolated repos keep X & Company Pages focused.")
                                    .font(.caption)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color.green.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Watch-Outs")
                                    .font(.caption.bold())
                                    .foregroundStyle(Color.orange)
                                Text("• Keep LinkedIn comments low-volume & approval-gated.")
                                    .font(.caption)
                                Text("• Check Debug & Logs if any selector fails after X/LinkedIn UI updates.")
                                    .font(.caption)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color.orange.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(4)
                }

                GroupBox("Live Account Schedules (Last Run / Next Run)") {
                    VStack(spacing: 8) {
                        ForEach(filteredAccounts) { acc in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(acc.label).font(.callout.bold())
                                    Text("Last: \(acc.lastRunAt?.formatted(date: .omitted, time: .shortened) ?? "—") · Next: \(nextDraftTime(for: acc))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(acc.postsSentToday) / \(acc.dailyPostCap) posts")
                                    .font(.caption.bold())
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(4)
                }

                GroupBox("Activity Logs (\(filteredJobs.count))") {
                    if filteredJobs.isEmpty {
                        Text("No browser jobs recorded yet for this filter.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(filteredJobs.prefix(20)) { job in
                                HStack {
                                    Text(job.accountLabel)
                                        .font(.caption.bold())
                                    Text(job.action.rawValue)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(job.text.prefix(60))
                                        .font(.caption)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(job.status.rawValue)
                                        .font(.caption.bold())
                                        .foregroundStyle(job.status == .completed ? Color.green : job.status == .failed ? Color.red : Color.orange)
                                }
                            }
                        }
                        .padding(4)
                    }
                }
            }
            .padding(16)
        }
    }

    private var selectedAccountLabel: String {
        selectedAccountId == "all"
            ? "All Accounts"
            : (store.accounts.first(where: { $0.id == selectedAccountId })?.label ?? "Account")
    }

    private var filteredAccounts: [SocialAccountProfile] {
        selectedAccountId == "all" ? store.accounts : store.accounts.filter { $0.id == selectedAccountId }
    }

    private var filteredPostsToday: Int {
        filteredAccounts.reduce(0) { $0 + $1.postsSentToday }
    }

    private var filteredScheduledCount: Int {
        store.drafts.filter { d in
            (selectedAccountId == "all" || d.accountId == selectedAccountId) && d.scheduledFor != nil
        }.count
    }

    private var filteredJobs: [ExtensionJob] {
        store.jobs.filter { job in
            let accOk = selectedAccountId == "all" || job.accountId == selectedAccountId
            let stOk = selectedJobFilter == "all" || job.status.rawValue == selectedJobFilter
            return accOk && stOk
        }
    }

    private func nextDraftTime(for acc: SocialAccountProfile) -> String {
        let next = store.drafts
            .filter { $0.accountId == acc.id && $0.scheduledFor != nil }
            .compactMap { $0.scheduledFor }
            .sorted()
            .first
        return next?.formatted(date: .omitted, time: .shortened) ?? "—"
    }

    private func metricBox(title: String, value: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold())
            Text(sub).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
