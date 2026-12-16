import Foundation

/// One idea from a Studio agent: a short title and the angle behind it.
public struct AgentIdea: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let angle: String

    public init(id: UUID = UUID(), title: String, angle: String) {
        self.id = id
        self.title = title
        self.angle = angle
    }
}

/// Prompts and parsing for the agent → ideas → draft workflow.
public enum AgentIdeas {
    /// How many ideas each agent is asked for.
    public static let ideaCount = 5

    /// What each agent is asked to suggest. The output format is added by `systemPrompt(for:)`.
    public static func brief(for agent: StudioAgentId) -> String {
        switch agent {
        case .researcher:
            return "Suggest post topic ideas based on the builder's recent work and current tech and AI trends."
        case .postMortem:
            return "Review the builder's recent activity and suggest post ideas that fix what is not working."
        case .newsRadar:
            return "Suggest timely post ideas from the builder's stack and domain."
        case .replyRadar:
            return "Suggest reply and engagement angles for indie builders. No product links or self-promotion."
        case .analyticsCoach:
            return "As a growth coach, suggest tomorrow's post ideas based on recent wins and flops."
        case .hookLab:
            return "Suggest scroll-stopping opening hooks, each with the post angle it leads into."
        }
    }

    public static func systemPrompt(for agent: StudioAgentId) -> String {
        """
        \(brief(for: agent))
        Never ask questions or ask for more context. If the context is thin, work from the account bio, persona and topic, and from what indie software builders post about.
        Every idea must be specific enough to write a post from today.
        \(ClaudeService.truthRule)
        Return ONLY a JSON array of \(ideaCount) objects with keys "title" (at most 12 words) and "angle" (1 to 2 sentences). No markdown, no extra text.
        """
    }

    /// The user prompt: who is posting, the optional topic, and the recent-work context.
    public static func userPrompt(handle: String, bio: String, persona: String, topic: String, context: String) -> String {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let lines: [String?] = [
            clean(handle).isEmpty ? nil : "Posting as: \(clean(handle))",
            clean(bio).isEmpty ? nil : "Bio: \(clean(bio))",
            clean(persona).isEmpty ? nil : "Persona: \(clean(persona))",
            clean(topic).isEmpty ? nil : "Focus the ideas on this topic: \(clean(topic))",
            "Recent work:\n" + (clean(context).isEmpty ? "(none found)" : clean(context)),
        ]
        return lines.compactMap { $0 }.joined(separator: "\n\n")
    }

    /// Reads ideas from Claude's JSON array. Anything else (such as a question back) gives no ideas.
    public static func parse(_ raw: String) -> [AgentIdea] {
        if let start = raw.firstIndex(of: "["), let end = raw.lastIndex(of: "]"), start < end,
           let data = String(raw[start...end]).data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            let ideas = array.compactMap { object -> AgentIdea? in
                let title = (object["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return nil }
                let angle = (object["angle"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return AgentIdea(title: title, angle: angle)
            }
            return ideas
        }
        return []
    }
}
