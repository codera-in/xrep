import SwiftUI
import XRepMacCore

/// Opens the ideas workflow for one Studio agent.
struct IdeaRequest: Identifiable {
    let id = UUID()
    let agent: StudioAgentId
}

/// Agent → ideas → pick one → refine with your own input → draft → Review & Send.
struct IdeaWorkflowView: View {
    @ObservedObject var store: AppStateStore
    let agent: StudioAgentId
    @Environment(\.dismiss) private var dismiss

    private enum Step { case generating, pick, drafting, done, failed }

    @State private var step: Step = .generating
    @State private var ideas: [AgentIdea] = []
    @State private var selected: AgentIdea.ID?
    @State private var ideaText = ""
    @State private var notes = ""
    /// Optional topic that steers the ideas, such as "Swift 6 migration" or "pricing my app".
    @State private var topic = ""
    @State private var format: PostFormat = .breakdown
    @State private var accountId = ""
    @State private var draftedText = ""
    @State private var message = ""

    private var xAccounts: [SocialAccountProfile] { store.accounts.filter { $0.platform == .x } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            switch step {
            case .generating:
                progress("Generating ideas from your recent work…")
            case .drafting:
                progress("Drafting your post…")
            case .failed:
                failure
            case .done:
                doneView
            case .pick:
                pickView
            }
        }
        .padding(20)
        .frame(minWidth: 760, minHeight: 560)
        .task {
            accountId = xAccounts.first?.id ?? ""
            await generate()
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(agent.title).font(.title2.bold())
                HStack(spacing: 6) {
                    stepLabel("1 Ideas", active: step == .generating || step == .pick)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    stepLabel("2 Refine", active: step == .pick)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    stepLabel("3 Draft", active: step == .drafting || step == .done)
                }
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private func stepLabel(_ text: String, active: Bool) -> some View {
        Text(text)
            .font(.caption.bold())
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .symbolEffect(.variableColor.iterative, options: .repeating)
                .foregroundStyle(.blue)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failure: some View {
        VStack(spacing: 12) {
            Text(message).foregroundStyle(.red).textSelection(.enabled)
            TextField("Topic (optional), e.g. pricing my Mac app", text: $topic)
                .textFieldStyle(.roundedBorder)
                .frame(width: 360)
                .onSubmit { Task { await generate() } }
            HStack {
                Button("Try again") { Task { await generate() } }
                Button("Close") { dismiss() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pickView: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Pick an idea").font(.headline)
                List(ideas, selection: $selected) { idea in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(idea.title).font(.callout.bold())
                        if !idea.angle.isEmpty {
                            Text(idea.angle).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                    .padding(.vertical, 4)
                    .tag(idea.id)
                }
                .frame(width: 300)
                TextField("Topic (optional), e.g. pricing my Mac app", text: $topic)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 300)
                    .onSubmit { Task { await generate() } }
                Button("New ideas") { Task { await generate() } }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Refine it").font(.headline)
                Text("Idea").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $ideaText)
                    .font(.body)
                    .frame(minHeight: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                Text("Your input (optional): a detail, a link to your site, a number, your opinion")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $notes)
                    .font(.body)
                    .frame(minHeight: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                HStack {
                    Picker("Format", selection: $format) {
                        ForEach(PostFormat.allCases, id: \.self) { fmt in
                            Text(fmt.label).tag(fmt)
                        }
                    }
                    .frame(width: 240)
                    if xAccounts.count > 1 {
                        Picker("Account", selection: $accountId) {
                            ForEach(xAccounts) { acc in Text(acc.label).tag(acc.id) }
                        }
                        .frame(width: 200)
                    }
                    Spacer()
                    Button("Draft post") { Task { await draft() } }
                        .buttonStyle(.glassProminent)
                        .disabled(ideaText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || xAccounts.isEmpty)
                }
                if xAccounts.isEmpty {
                    Text("Add an X account in Settings → Accounts first.").font(.caption).foregroundStyle(.red)
                }
            }
        }
        .onChange(of: selected) { _, newValue in
            guard let idea = ideas.first(where: { $0.id == newValue }) else { return }
            ideaText = idea.angle.isEmpty ? idea.title : "\(idea.title)\n\(idea.angle)"
        }
    }

    private var doneView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Added to Review & Send", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.headline)
            ScrollView {
                Text(draftedText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button("Draft another from these ideas") { step = .pick }
                Spacer()
                Button("Open Review & Send") {
                    NotificationCenter.default.post(name: .xrepOpenReview, object: nil)
                    dismiss()
                }
                .buttonStyle(.glassProminent)
            }
        }
    }

    // MARK: Actions

    private func generate() async {
        step = .generating
        let account = xAccounts.first(where: { $0.id == accountId }) ?? xAccounts.first
        let (ctx, _) = await store.composeContextStringAsync(for: account)
        do {
            let res = try await ClaudeService.callText(
                apiKey: store.secrets.value("anthropicApiKey"),
                model: store.config.claudeModel,
                systemPrompt: AgentIdeas.systemPrompt(for: agent),
                userPrompt: AgentIdeas.userPrompt(
                    handle: account?.targetHandleOrUrl ?? "",
                    bio: account?.bio ?? "",
                    persona: account?.personaPrompt ?? "",
                    topic: topic,
                    context: ctx
                ),
                maxTokens: 900
            )
            store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
            let parsed = AgentIdeas.parse(res.text)
            guard !parsed.isEmpty else {
                message = "Claude did not return ideas. Add a topic, or add a bio to your X account in Settings → Accounts, then try again."
                store.log(level: .warn, source: agent.title, message: "No ideas parsed. Reply began: \(res.text.prefix(120))")
                step = .failed
                return
            }
            ideas = parsed
            selected = parsed.first?.id
            if let first = parsed.first {
                ideaText = first.angle.isEmpty ? first.title : "\(first.title)\n\(first.angle)"
            }
            store.log(level: .info, source: agent.title, message: "Generated \(parsed.count) ideas.")
            step = .pick
        } catch {
            message = error.localizedDescription
            store.log(level: .error, source: agent.title, message: error.localizedDescription)
            step = .failed
        }
    }

    private func draft() async {
        guard let acc = xAccounts.first(where: { $0.id == accountId }) ?? xAccounts.first else { return }
        step = .drafting
        let (ctx, sourceLabel) = await store.composeContextStringAsync(for: acc)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [
            "Idea:\n\(ideaText)",
            trimmedNotes.isEmpty ? nil : "My own input (use it, keep my facts exact):\n\(trimmedNotes)",
            ctx,
        ].compactMap { $0 }.joined(separator: "\n\n")
        do {
            let res = try await ClaudeService.generateAccountPost(
                apiKey: store.secrets.value("anthropicApiKey"),
                model: store.config.claudeModel,
                account: acc,
                format: format,
                context: combined,
                hook: nil,
                idea: ideaText
            )
            store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
            store.drafts.insert(
                QueuedPostDraft(
                    accountId: acc.id,
                    accountLabel: acc.label,
                    platform: acc.platform,
                    targetUrl: nil,
                    format: format,
                    title: res.title,
                    postText: res.postText,
                    sourceSummary: "\(agent.title) · \(sourceLabel)"
                ),
                at: 0
            )
            store.saveDrafts()
            store.log(level: .info, source: agent.title, message: "Drafted a post for \(acc.label).")
            draftedText = res.postText
            step = .done
        } catch {
            message = error.localizedDescription
            store.log(level: .error, source: agent.title, message: "Draft failed: \(error.localizedDescription)")
            step = .failed
        }
    }
}
