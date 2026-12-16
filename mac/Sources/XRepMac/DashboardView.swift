import SwiftUI
import XRepMacCore

/// Home screen: what is waiting, what was posted today, what it costs, and what went wrong recently.
struct DashboardView: View {
    @ObservedObject var store: AppStateStore
    @State private var mode: String = "auto"
    @State private var automationOn: Bool = false
    /// The metric whose last-10-days chart is open.
    @State private var chartMetric: ActivityMetric?

    private let columns = [GridItem(.adaptive(minimum: 180), spacing: 12)]

    private var problems: [DebugLogEntry] {
        Array(store.debugLogs.filter { $0.level == .error || $0.level == .warn }.prefix(5))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                ServiceIssuesBanner(store: store)

                LazyVGrid(columns: columns, spacing: 12) {
                    StatCard(title: "To review", value: "\(store.drafts.count)", note: "drafts in Review & Send", icon: "tray.full")
                    StatCard(title: "Scheduled", value: "\(scheduled.count)", note: scheduled.first?.scheduledFor.map { "next \(whenText($0))" } ?? "nothing on Zernio yet", icon: "calendar")
                    StatCard(title: "Posted today", value: "\(postedToday(nil))", note: "X \(postedToday(.x)) · LinkedIn \(postedToday(.linkedin))", icon: "paperplane")
                    StatCard(title: "Spent today", value: String(format: "$%.2f", store.usage.totalUsdToday + zernioUsdToday),
                             note: String(format: "Claude $%.2f · Zernio $%.2f", store.usage.totalUsdToday, zernioUsdToday), icon: "dollarsign.circle")
                }

                activityRow

                if !setupIssues.isEmpty { needsYou }

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        comingUp.frame(minWidth: 420, maxWidth: .infinity)
                        controls.frame(width: 300)
                    }
                    VStack(spacing: 12) { comingUp; controls }
                }

                accountsCard
                problemsCard
            }
            .padding(20)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { mode = readMode(); automationOn = readAutomation() }
    }

    // MARK: sections

    /// Today's counts of what XRep did, from its own records (never read from X). Click one for 10 days.
    private var activityRow: some View {
        Card(title: "Today's activity", trailing: "click a number for the last 10 days") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 10) {
                ForEach(ActivityMetric.allCases) { metric in
                    Button { chartMetric = metric } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(store.activityToday(metric))").font(.system(size: 24, weight: .bold, design: .rounded))
                            HStack(spacing: 4) {
                                Text(metric.label).font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chart.bar.xaxis").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(metric.label): last 10 days")
                }
            }
        }
        .sheet(item: $chartMetric) { metric in
            ActivityChartSheet(store: store, metric: metric)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Dashboard").font(.largeTitle.bold())
            Spacer()
            HStack(spacing: 14) {
                Dot(on: store.extensionConnected, label: "Chrome")
                Dot(on: store.hasSecret(AppStateStore.zernioKeyName), label: "Zernio X")
                Dot(on: store.hasSecret(AppStateStore.zernioLinkedInKeyName), label: "Zernio LinkedIn")
                Dot(on: store.hasSecret("anthropicApiKey"), label: "Claude")
            }
            .font(.caption)
        }
    }

    private var controls: some View {
        Card(title: "Automation", trailing: automationOn ? "On" : "Off", trailingColor: automationOn ? .green : .secondary) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Auto-replies on X", isOn: Binding(get: { automationOn }, set: { setAutomation($0) }))
                    .toggleStyle(.switch)
                Picker("Mode", selection: Binding(get: { mode }, set: { setMode($0) })) {
                    Text("Dry Run").tag("dry_run")
                    Text("Approval").tag("approval")
                    Text("Auto-Post").tag("auto")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(mode == "dry_run"
                     ? "Runs on a schedule but posts nothing."
                     : mode == "auto"
                     ? "Posts replies to X without review."
                     : "Replies wait for you to approve them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var comingUp: some View {
        let week = scheduled.filter { ($0.scheduledFor ?? .distantFuture) < Date().addingTimeInterval(7 * 86_400) }
        return Card(title: "Coming up", trailing: "next 7 days · \(week.count)") {
            VStack(alignment: .leading, spacing: 0) {
                if week.isEmpty {
                    Text("Nothing scheduled. Plan posts in Write.").foregroundStyle(.secondary)
                }
                ForEach(Array(week.prefix(6).enumerated()), id: \.element.id) { i, job in
                    if i > 0 { Divider().padding(.vertical, 8) }
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.scheduledFor.map { $0.formatted(.dateTime.weekday(.abbreviated).day()) } ?? "–").font(.callout.bold())
                            Text(job.scheduledFor.map { $0.formatted(date: .omitted, time: .shortened) } ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(width: 70, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            AccountChip(label: job.accountLabel, platform: job.platform)
                            Text(job.text).font(.callout).lineLimit(2).foregroundStyle(.primary)
                        }
                    }
                }
                if week.count > 6 {
                    Text("+ \(week.count - 6) more in Review & Send → Sent").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                }
            }
        }
    }

    /// Only when something needs the owner: a missing key or an unlinked company page.
    private var needsYou: some View {
        Card(title: "Needs you", trailing: "\(setupIssues.count)", trailingColor: .orange) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(setupIssues, id: \.self) { issue in
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        Text(issue).font(.callout)
                        Spacer()
                    }
                }
                Button("Open Settings") { NotificationCenter.default.post(name: .xrepOpenSettings, object: nil) }
                    .buttonStyle(.link).font(.caption)
            }
        }
    }

    private var accountsCard: some View {
        Card(title: "Accounts", trailing: "\(store.accounts.count)") {
            VStack(alignment: .leading, spacing: 0) {
                if store.accounts.isEmpty {
                    Text("No accounts yet. Add one in Settings → Accounts.").foregroundStyle(.secondary)
                }
                ForEach(Array(store.accounts.enumerated()), id: \.element.id) { i, acc in
                    if i > 0 { Divider().padding(.vertical, 8) }
                    HStack(spacing: 12) {
                        AccountChip(label: acc.label, platform: acc.platform).frame(width: 170, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: Double(min(acc.postsSentToday, max(acc.dailyPostCap, 1))), total: Double(max(acc.dailyPostCap, 1)))
                                .tint(acc.postsSentToday >= acc.dailyPostCap ? .orange : .accentColor)
                            Text("\(acc.postsSentToday) of \(acc.dailyPostCap) today").font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: 160)
                        Text("\(scheduled.filter { $0.accountId == acc.id }.count) scheduled").font(.caption).foregroundStyle(.secondary)
                            .frame(width: 80, alignment: .leading)
                        Spacer(minLength: 4)
                        Text(zernioName(acc)).font(.caption).lineLimit(1)
                            .foregroundStyle(acc.kind == .companyPage && acc.zernioAccountId == nil ? Color.orange : Color.secondary)
                    }
                }
            }
        }
    }

    private var problemsCard: some View {
        Card(title: "Recent problems", trailing: problems.isEmpty ? "none" : "\(problems.count)",
             trailingColor: problems.isEmpty ? .green : .secondary) {
            VStack(alignment: .leading, spacing: 0) {
                if problems.isEmpty {
                    Text("Nothing went wrong recently.").foregroundStyle(.secondary)
                }
                ForEach(Array(problems.enumerated()), id: \.element.id) { i, entry in
                    if i > 0 { Divider().padding(.vertical, 8) }
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: entry.level == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(entry.level == .error ? Color.red : Color.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.readable(entry.message)).font(.callout).lineLimit(3).textSelection(.enabled)
                            Text("\(entry.source) · \(entry.timestamp.formatted(.relative(presentation: .named)))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !problems.isEmpty {
                    Text("Full history in Logs").font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                }
            }
        }
    }

    /// The Operating mode the extension uses, read from the same settings the Essentials screen edits.
    private func readMode() -> String {
        let doc = ExtensionSettingsDocument(data: store.extensionSettingsData())
        return doc.string("mode", default: "auto")
    }

    /// Writes the mode to the shared settings file. The extension picks it up on its next read.
    private func setMode(_ newMode: String) {
        var doc = ExtensionSettingsDocument(data: store.extensionSettingsData())
        doc.set("mode", newMode)
        guard let data = try? doc.data(), store.saveExtensionSettings(data) else {
            store.statusMessage = "Could not save the mode."
            return
        }
        mode = newMode
        store.statusMessage = "Mode set. The Chrome extension picks it up within a few seconds."
    }

    private func readAutomation() -> Bool {
        ExtensionSettingsDocument(data: store.extensionSettingsData()).bool("enabled", default: false)
    }

    /// Turns automation on or off. The mode decides whether it posts or only simulates.
    private func setAutomation(_ on: Bool) {
        var doc = ExtensionSettingsDocument(data: store.extensionSettingsData())
        doc.set("enabled", on)
        guard let data = try? doc.data(), store.saveExtensionSettings(data) else {
            store.statusMessage = "Could not save automation."
            return
        }
        automationOn = on
        store.statusMessage = on ? "Automation on (Dry Run). The extension picks it up shortly." : "Automation off."
    }

    /// One line for the header: mode, then whether automation is running.
    private var statusLine: String {
        let state = automationOn ? "Automation on" : "Automation off"
        return "\(modeLabel) · \(state)"
    }

    private var modeLabel: String {
        switch mode {
        case "dry_run": return "Dry Run"
        case "approval": return "Approval Queue"
        default: return "Auto-Post"
        }
    }

    /// Posts waiting on Zernio, soonest first.
    private var scheduled: [ExtensionJob] {
        store.jobs.filter { $0.status == .scheduled && $0.viaZernio }
            .sorted { ($0.scheduledFor ?? .distantFuture) < ($1.scheduledFor ?? .distantFuture) }
    }

    private func postedToday(_ platform: SocialPlatform?) -> Int {
        store.accounts.filter { platform == nil || $0.platform == platform }.reduce(0) { $0 + $1.postsSentToday }
    }

    /// What X charged through Zernio for today's posts (LinkedIn posts carry no per-post charge here).
    private var zernioUsdToday: Double {
        store.jobs.filter { $0.viaZernio && $0.platform == .x && $0.status == .completed && $0.updatedAt.map(Calendar.current.isDateInToday) == true }
            .reduce(0) { $0 + (ZernioClient.hasLink($1.text) ? ZernioClient.linkPostUsd : ZernioClient.plainPostUsd) }
    }

    /// "Zernio @imsedhu", "Zernio default", or "not linked" for a company page.
    private func zernioName(_ acc: SocialAccountProfile) -> String {
        if let name = acc.zernioAccountName { return "Zernio \(name)" }
        if acc.kind == .companyPage { return "not linked to Zernio" }
        return store.hasSecret(AppStateStore.zernioKeyName(for: acc.platform)) ? "Zernio default" : "no Zernio key"
    }

    /// "9:30 AM" today, else "Thu 18 Dec, 9:30 AM".
    private func whenText(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    /// What needs fixing before posting works: missing keys and company pages not linked to Zernio.
    private var setupIssues: [String] {
        var out: [String] = []
        if !store.hasSecret("anthropicApiKey") { out.append("Add the Anthropic key: nothing can be written without it.") }
        if !store.hasSecret(AppStateStore.zernioKeyName) { out.append("Add the Zernio X key: X posts go through Chrome until then.") }
        if !store.hasSecret(AppStateStore.zernioLinkedInKeyName) { out.append("Add the Zernio LinkedIn key: LinkedIn posts cannot be scheduled.") }
        for acc in store.accounts where acc.kind == .companyPage && acc.zernioAccountId == nil {
            out.append("Link \(acc.label) to Zernio in Settings → Accounts.")
        }
        return out
    }

    /// The "message" inside an API's JSON error, else the text as it is.
    static func readable(_ message: String) -> String {
        guard let start = message.firstIndex(of: "{"),
              let data = String(message[start...]).data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return message }
        let inner = (obj["error"] as? [String: Any])?["message"] as? String ?? obj["message"] as? String ?? obj["error"] as? String
        guard let inner else { return message }
        let prefix = message[..<start].trimmingCharacters(in: .whitespaces)
        return prefix.isEmpty ? inner : "\(prefix) \(inner)"
    }

}

/// A dashboard section: title and a short note on the right, content below, one consistent frame.
struct Card<Content: View>: View {
    let title: String
    var trailing: String = ""
    var trailingColor: Color = .secondary
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Spacer()
                if !trailing.isEmpty { Text(trailing).font(.caption.bold()).foregroundStyle(trailingColor) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.18)))
    }
}

private struct StatCard: View {
    let title: String
    let value: String
    let note: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title.uppercased(), systemImage: icon).font(.caption2.bold()).foregroundStyle(.secondary)
            Text(value).font(.system(size: 28, weight: .bold, design: .rounded))
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.18)))
    }
}

/// A coloured status dot with a label, for the header.
private struct Dot: View {
    let on: Bool
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(on ? Color.green : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
            Text(label).foregroundStyle(on ? Color.primary : Color.secondary)
        }
    }
}

/// The account name in a platform-coloured capsule.
struct AccountChip: View {
    let label: String
    let platform: SocialPlatform

    var body: some View {
        Text(label)
            .font(.caption.bold())
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(platform == .x ? Color.blue.opacity(0.2) : Color.indigo.opacity(0.28), in: Capsule())
    }
}

