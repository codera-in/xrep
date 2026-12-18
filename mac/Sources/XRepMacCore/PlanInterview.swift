import Foundation

/// One question Claude asked and what the owner said (or that they skipped it).
public struct InterviewTurn: Codable, Sendable, Equatable {
    public var question: String
    public var answer: String?
    public var skipped: Bool = false

    public init(question: String, answer: String? = nil, skipped: Bool = false) {
        self.question = question
        self.answer = answer
        self.skipped = skipped
    }
}

/// A line Claude guessed from the answers. Only used in drafts when the owner keeps it.
public struct InterviewGuess: Codable, Sendable, Equatable {
    public var text: String
    public var kept: Bool = false
}

/// A post question suggested from the interview.
public struct InterviewIdea: Codable, Sendable, Equatable {
    public var title: String
    /// Which answers it comes from and who it is for: "From: Q1, Q2 · a short story post".
    public var note: String
    public var picked: Bool
}

/// The "Interview me" run on the Write screen: questions first, then what Claude understood.
/// Saved with the plan so a reopened app keeps the answers.
public struct PlanInterview: Codable, Sendable, Equatable {
    /// What the first question is about: the topic, or recent repo work when the topic is empty.
    public var seed: String
    /// Shown under the first question: "your topic" or "recent work in xrep, se-harness".
    public var basedOn: String
    public var turns: [InterviewTurn] = []
    /// Set once the interview ends: the facts the owner gave, in plain words.
    public var told: [String]?
    public var guessed: [InterviewGuess] = []
    public var ideas: [InterviewIdea] = []

    public init(seed: String, basedOn: String) {
        self.seed = seed
        self.basedOn = basedOn
    }

    public var isSummarized: Bool { told != nil }
    /// The facts that may go into drafts: everything told, plus the guesses the owner kept.
    public var confirmedFacts: [String] { (told ?? []) + guessed.filter(\.kept).map(\.text) }
}

/// The interview's two Claude calls. Defaults to Claude; tests put fakes here.
public struct InterviewWriter: Sendable {
    public var nextQuestion: @MainActor (_ interview: PlanInterview, _ store: AppStateStore) async throws -> String
    public var summarize: @MainActor (_ interview: PlanInterview, _ store: AppStateStore) async throws -> (told: [String], guessed: [String], ideas: [(title: String, note: String)])

    public init(
        nextQuestion: @escaping @MainActor (_ interview: PlanInterview, _ store: AppStateStore) async throws -> String,
        summarize: @escaping @MainActor (_ interview: PlanInterview, _ store: AppStateStore) async throws -> (told: [String], guessed: [String], ideas: [(title: String, note: String)])
    ) {
        self.nextQuestion = nextQuestion
        self.summarize = summarize
    }
}

extension AppStateStore {
    /// The interview stops after this many questions; the owner can stop sooner.
    public static let interviewMaxQuestions = 4
    /// At most this many post questions are picked, so at most this many interview posts per account.
    public static let interviewMaxIdeas = 3

    /// Starts an interview about the topic, or about recent repo work when the topic is empty.
    public func startInterview() async {
        guard !interviewBusy else { return }
        let topic = plan.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        var interview: PlanInterview
        if !topic.isEmpty {
            interview = PlanInterview(seed: topic, basedOn: "your topic")
        } else {
            let snapshot = await contextSnapshot(days: 7)
            let repos = snapshot.repos.filter { !$0.recentCommits.isEmpty }.prefix(3)
            let seed = repos.map { "\($0.name): \($0.recentCommits.prefix(5).joined(separator: " | "))" }.joined(separator: "\n")
            interview = PlanInterview(
                seed: seed.isEmpty ? "Something they did or learned this week while building." : seed,
                basedOn: repos.isEmpty ? "your week" : "recent work in \(repos.map(\.name).joined(separator: ", "))"
            )
        }
        plan.interview = interview
        plan.justScheduled = nil
        savePlan()
        await askNextQuestion()
    }

    /// Saves the answer to the open question, then asks the next one (or sums up after the last).
    public func answerInterview(_ text: String) async {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, var interview = plan.interview, let last = interview.turns.indices.last,
              interview.turns[last].answer == nil, !interview.turns[last].skipped else { return }
        interview.turns[last].answer = answer
        plan.interview = interview
        savePlan()
        await continueInterview()
    }

    public func skipInterviewQuestion() async {
        guard var interview = plan.interview, let last = interview.turns.indices.last,
              interview.turns[last].answer == nil else { return }
        interview.turns[last].skipped = true
        plan.interview = interview
        savePlan()
        await continueInterview()
    }

    /// Ends the questions and asks Claude what it understood. Needs at least one answer.
    public func finishInterview() async {
        guard !interviewBusy, var interview = plan.interview else { return }
        // An open, unanswered question is dropped rather than sent as blank.
        if let last = interview.turns.indices.last, interview.turns[last].answer == nil, !interview.turns[last].skipped {
            interview.turns.removeLast()
        }
        guard interview.turns.contains(where: { $0.answer != nil }) else {
            statusMessage = "Answer at least one question first."
            return
        }
        interviewBusy = true
        defer { interviewBusy = false }
        do {
            statusMessage = "Reading your answers…"
            let res = try await interviewWriter.summarize(interview, self)
            interview.told = res.told
            interview.guessed = res.guessed.map { InterviewGuess(text: $0) }
            interview.ideas = res.ideas.prefix(Self.interviewMaxIdeas).enumerated().map { i, idea in
                InterviewIdea(title: idea.title, note: idea.note, picked: i == 0)
            }
            plan.interview = interview
            savePlan()
            statusMessage = interview.ideas.isEmpty ? "No post questions came out of that. Interview again?" : "Check what I understood, then pick."
        } catch {
            log(level: .error, source: "Write", message: "Interview summary failed: \(error.localizedDescription)")
            statusMessage = error.localizedDescription
        }
    }

    public func cancelInterview() {
        plan.interview = nil
        savePlan()
    }

    public func removeInterviewFact(_ index: Int) {
        guard var interview = plan.interview, var told = interview.told, told.indices.contains(index) else { return }
        told.remove(at: index)
        interview.told = told
        plan.interview = interview
        savePlan()
    }

    public func toggleInterviewGuess(_ index: Int) {
        guard plan.interview?.guessed.indices.contains(index) == true else { return }
        plan.interview?.guessed[index].kept.toggle()
        savePlan()
    }

    public func toggleInterviewIdea(_ index: Int) {
        guard let ideas = plan.interview?.ideas, ideas.indices.contains(index) else { return }
        plan.interview?.ideas[index].picked.toggle()
        savePlan()
    }

    /// Step 1 → 2 from an interview: each picked question becomes an angle carrying the confirmed
    /// facts. On a multi-day plan the remaining dates get angles from "Ideas from", as before.
    public func useInterviewAngles() async {
        guard let interview = plan.interview, interview.isSummarized else { return }
        let picked = interview.ideas.filter(\.picked).map(\.title)
        guard !picked.isEmpty else { statusMessage = "Pick at least one post question."; return }
        let targets = accounts.filter { plan.accountIds.contains($0.id) }
        guard !targets.isEmpty else { statusMessage = "Tick at least one account."; return }
        let facts = interview.confirmedFacts
        if plan.topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            plan.topic = picked[0]
        }
        var rows: [PlanRow] = []
        for acc in targets {
            var dates = planDates(for: acc.id)
            // A single post still gets one row per picked question, each at its own free time.
            while dates.count < picked.count { dates.append(nextFreeSlot(accountId: acc.id, times: plan.times.isEmpty ? nil : plan.times)) }
            for (i, title) in picked.enumerated() {
                var row = PlanRow(accountId: acc.id, date: dates[i], style: plan.style ?? .buildInPublic, angle: title)
                row.facts = facts
                rows.append(row)
            }
            let rest = Array(dates.dropFirst(picked.count))
            if plan.days > 1, !rest.isEmpty {
                do {
                    let angles = try await angleWriter(acc, plan, rest.count, picked, self)
                    for (i, date) in rest.enumerated() where i < angles.count {
                        rows.append(PlanRow(accountId: acc.id, date: date, style: plan.style ?? angles[i].style, angle: angles[i].angle))
                    }
                } catch {
                    log(level: .error, source: acc.label, message: "Angles failed: \(error.localizedDescription)")
                    statusMessage = error.localizedDescription
                }
            }
        }
        plan.rows = rows.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        plan.interview = nil
        savePlan()
        statusMessage = "\(rows.count) angle\(rows.count == 1 ? "" : "s") ready. Edit them, then Write drafts."
    }

    private func continueInterview() async {
        guard let interview = plan.interview else { return }
        if interview.turns.count >= Self.interviewMaxQuestions {
            await finishInterview()
        } else {
            await askNextQuestion()
        }
    }

    private func askNextQuestion() async {
        guard var interview = plan.interview else { return }
        interviewBusy = true
        defer { interviewBusy = false }
        do {
            let q = try await interviewWriter.nextQuestion(interview, self)
            interview.turns.append(InterviewTurn(question: q))
            plan.interview = interview
            savePlan()
        } catch {
            log(level: .error, source: "Write", message: "Interview question failed: \(error.localizedDescription)")
            statusMessage = error.localizedDescription
        }
    }

    /// The facts line added to a draft written from an interview angle.
    static func factsRule(_ facts: [String]) -> String {
        guard !facts.isEmpty else { return "" }
        return "\n\nFacts the owner confirmed (use only these as facts; do not invent numbers, users, results, events or quotes):\n"
            + facts.map { "- \($0)" }.joined(separator: "\n")
    }

    // MARK: Claude

    public static let claudeInterviewWriter = InterviewWriter(
        nextQuestion: { interview, store in
            let sys = """
            You interview a builder so they can write a social post from something that really happened to them.
            Ask ONE short question (at most 25 words). Ask about one specific occasion: what they did, what was hard, \
            a choice they made, what came of it, or what they are still unsure about. Build on their earlier answers; \
            if they skipped a question, move to a different angle. Never state or assume facts they have not said.
            Reply with the question only.
            """
            let res = try await ClaudeService.callText(
                apiKey: store.secrets.value("anthropicApiKey"), model: store.config.claudeModel,
                systemPrompt: sys, userPrompt: interviewTranscript(interview), maxTokens: 120)
            store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
            return res.text.trimmingCharacters(in: CharacterSet(charactersIn: "\"' \n"))
        },
        summarize: { interview, store in
            let sys = """
            Read this interview with a builder. Separate what they actually said from what you infer.
            - "told": short plain sentences, each something they stated in an answer. Nothing else.
            - "guessed": things you infer but they did not say (at most 3).
            - "ideas": 1 to 3 genuinely different post questions a reader would care about, each built only on "told". \
            "note" says which answers it uses and the kind of post, e.g. "From: Q1, Q2 · a short story post".
            Never turn one experience into a universal rule. Never add numbers, users or results they did not give.
            Return ONLY JSON: {"told":["..."],"guessed":["..."],"ideas":[{"title":"...","note":"..."}]}
            """
            let res = try await ClaudeService.callText(
                apiKey: store.secrets.value("anthropicApiKey"), model: store.config.claudeModel,
                systemPrompt: sys, userPrompt: interviewTranscript(interview), maxTokens: 700)
            store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
            guard let parsed = parseInterviewSummary(res.text) else {
                throw NSError(domain: "XRepMac", code: 500, userInfo: [NSLocalizedDescriptionKey: "Could not read the interview summary. Try Enough again."])
            }
            return parsed
        }
    )

    static func interviewTranscript(_ interview: PlanInterview) -> String {
        var lines = ["What this is about:\n\(interview.seed)"]
        for (i, turn) in interview.turns.enumerated() {
            lines.append("Q\(i + 1): \(turn.question)")
            if let a = turn.answer { lines.append("A\(i + 1): \(a)") } else if turn.skipped { lines.append("A\(i + 1): (skipped)") }
        }
        if interview.turns.isEmpty { lines.append("Ask the first question.") }
        return lines.joined(separator: "\n")
    }

    static func parseInterviewSummary(_ raw: String) -> (told: [String], guessed: [String], ideas: [(title: String, note: String)])? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end,
              let obj = try? JSONSerialization.jsonObject(with: Data(raw[start...end].utf8)) as? [String: Any] else { return nil }
        func strings(_ key: String) -> [String] {
            ((obj[key] as? [Any]) ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let ideas: [(title: String, note: String)] = ((obj["ideas"] as? [[String: Any]]) ?? []).compactMap { item in
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
            return (title, (item["note"] as? String) ?? "")
        }
        return (strings("told"), strings("guessed"), ideas)
    }
}
