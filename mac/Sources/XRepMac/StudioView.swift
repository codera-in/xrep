import SwiftUI
import XRepMacCore

struct StudioView: View {
    @ObservedObject var store: AppStateStore
    @State private var idea: String = ""
    @State private var format: PostFormat = .breakdown
    @State private var selectedAccountIds: Set<String> = []
    @State private var agentSummaries: [StudioAgentId: String] = [:]
    @State private var isBusy: Bool = false

    private let columns = [GridItem(.adaptive(minimum: 240), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Hook Lab & Isolated Multi-Account Content Matrix") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 12) {
                            TextEditor(text: $idea)
                                .font(.body)
                                .frame(height: 68)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                            VStack(alignment: .leading, spacing: 8) {
                                Picker("Format", selection: $format) {
                                    ForEach(PostFormat.allCases, id: \.self) { fmt in
                                        Text("\(fmt.label) (\(fmt.driver))").tag(fmt)
                                    }
                                }
                                .frame(width: 280)

                                HStack {
                                    Button("Generate 10 Hooks") {
                                        Task { await runHooks() }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(isBusy)

                                    Button("Draft Selected Accounts") {
                                        Task { await draftForAccounts(hook: nil) }
                                    }
                                    .disabled(isBusy)
                                }
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                Text("Target Accounts:").font(.caption).foregroundStyle(.secondary)
                                ForEach(store.accounts) { acc in
                                    Toggle(acc.label, isOn: Binding(
                                        get: { effectiveSelectedIds.contains(acc.id) },
                                        set: { isOn in
                                            var next = effectiveSelectedIds
                                            if isOn { next.insert(acc.id) } else if next.count > 1 { next.remove(acc.id) }
                                            selectedAccountIds = next
                                        }
                                    ))
                                    .toggleStyle(.checkbox)
                                    .font(.caption)
                                }
                            }
                        }

                        if !store.hooks.isEmpty {
                            Divider()
                            ForEach(Array(store.hooks.enumerated()), id: \.offset) { idx, hook in
                                HStack {
                                    Text("#\(idx + 1) \(hook)")
                                        .font(.callout)
                                    Spacer()
                                    Button("Draft Selected →") {
                                        Task { await draftForAccounts(hook: hook) }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(isBusy)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .padding(6)
                }

                Text("Studio Agents")
                    .font(.headline)

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(StudioAgentId.allCases, id: \.self) { agent in
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(agent.scheduleBadge)
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.08))
                                        .clipShape(Capsule())
                                    Spacer()
                                }
                                Text(agent.title)
                                    .font(.title3.bold())
                                Text("WHAT IT SENDS ME")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(agent.whatItSends)
                                    .font(.callout)
                                HStack {
                                    Text("→ \(agent.actionLine)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Run") {
                                        Task { await runStudioAgent(agent) }
                                    }
                                    .disabled(isBusy)
                                }
                                if let summary = agentSummaries[agent], !summary.isEmpty {
                                    Divider()
                                    Text(summary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(4)
                                }
                            }
                            .padding(4)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private var effectiveSelectedIds: Set<String> {
        selectedAccountIds.isEmpty ? Set(store.accounts.map(\.id)) : selectedAccountIds
    }

    private func runStudioAgent(_ agent: StudioAgentId) async {
        if agent == .hookLab {
            await runHooks()
            return
        }
        isBusy = true
        defer { isBusy = false }

        // Safe Copilot Mode: run local Claude analysis from Git + Claude + Antigravity + Manual Notes (zero browser scraping)
        let (ctx, _) = store.composeContextString()
        let statsLine = store.accounts.map { "\($0.label): \($0.postsSentToday)/\($0.dailyPostCap) posts" }.joined(separator: ", ")
        let sysPrompt: String
        switch agent {
        case .researcher:
            sysPrompt = "Suggest 3 high-performing topic angles based on the builder's recent work and current tech/AI trends."
        case .postMortem:
            sysPrompt = "Review the builder's recent activity and give 1 concrete improvement to focus on in today's posts."
        case .newsRadar:
            sysPrompt = "Highlight 2 timely angles from the builder's stack/domain worth posting about today."
        case .replyRadar:
            sysPrompt = "Suggest 3 smart reply/engagement angles for indie builders (no product links or spammy self-promo)."
        case .analyticsCoach, .hookLab:
            sysPrompt = "You are an X & LinkedIn growth coach. Give 3 concise bullet points: Today's Wins, Watch-Outs, and Tomorrow's Top 2 Post Angles."
        }
        let prompt = """
        Accounts: \(statsLine)
        API Cost Today: $\(String(format: "%.3f", store.usage.totalUsdToday))
        Context:
        \(ctx)
        """
        do {
            let res = try await ClaudeService.callText(
                apiKey: store.anthropicApiKey,
                model: store.config.claudeModel,
                systemPrompt: sysPrompt,
                userPrompt: prompt,
                maxTokens: 450
            )
            store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
            agentSummaries[agent] = res.text
            store.log(level: .info, source: agent.title, message: "\(agent.title) report generated (local context, zero scraping).")
            store.statusMessage = "\(agent.title) updated"
        } catch {
            store.log(level: .error, source: agent.title, message: error.localizedDescription)
            store.statusMessage = error.localizedDescription
        }
    }

    private func runHooks() async {
        isBusy = true
        defer { isBusy = false }
        let firstAcc = store.accounts.first { effectiveSelectedIds.contains($0.id) }
        let (ctx, _) = store.composeContextString(for: firstAcc)
        let combined = [idea.isEmpty ? nil : "Idea:\n\(idea)", ctx].compactMap { $0 }.joined(separator: "\n\n")
        do {
            store.statusMessage = "Generating 10 hooks..."
            let res = try await ClaudeService.generateHooks(
                apiKey: store.anthropicApiKey,
                model: store.config.claudeModel,
                format: format,
                context: combined
            )
            store.hooks = res.hooks
            store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
            store.log(level: .info, source: "Hook Lab", message: "Generated \(res.hooks.count) hooks (\(res.inputTokens) in / \(res.outputTokens) out)")
            store.statusMessage = "Generated \(res.hooks.count) hooks"
        } catch {
            store.log(level: .error, source: "Hook Lab", message: error.localizedDescription)
            store.statusMessage = error.localizedDescription
        }
    }

    private func draftForAccounts(hook: String?) async {
        isBusy = true
        defer { isBusy = false }
        let targets = store.accounts.filter { effectiveSelectedIds.contains($0.id) }
        var created = 0
        for acc in targets {
            let (ctx, sourceLabel) = store.composeContextString(for: acc)
            let combined = [idea.isEmpty ? nil : "Idea:\n\(idea)", ctx].compactMap { $0 }.joined(separator: "\n\n")
            do {
                store.statusMessage = "Drafting for \(acc.label)..."
                let res = try await ClaudeService.generateAccountPost(
                    apiKey: store.anthropicApiKey,
                    model: store.config.claudeModel,
                    account: acc,
                    format: format,
                    context: combined,
                    hook: hook
                )
                store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
                let targetUrl: String? = (acc.platform == .linkedin && acc.kind == .companyPage) ? acc.targetHandleOrUrl : nil
                store.drafts.insert(
                    QueuedPostDraft(
                        accountId: acc.id,
                        accountLabel: acc.label,
                        platform: acc.platform,
                        targetUrl: targetUrl,
                        format: format,
                        title: res.title,
                        postText: res.postText,
                        sourceSummary: sourceLabel
                    ),
                    at: 0
                )
                created += 1
            } catch {
                store.log(level: .error, source: acc.label, message: "Draft failed: \(error.localizedDescription)")
                store.statusMessage = error.localizedDescription
            }
        }
        store.saveDrafts()
        if created > 0 {
            store.statusMessage = "Added \(created) isolated draft(s) to Approval Queue"
        }
    }
}
