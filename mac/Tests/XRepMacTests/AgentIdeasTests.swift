import Testing
@testable import XRepMacCore

@Test func writersForbidInventedFacts() {
    // Posts go out under the owner's name: every writer prompt carries the truth rule.
    #expect(ClaudeService.truthRule.contains("Never invent numbers"))
    #expect(AgentIdeas.systemPrompt(for: .hookLab).contains("TRUTH RULE"))
}

@Test func everyFormatHasALinkedInShape() {
    // LinkedIn drafts follow the chosen format instead of one fixed style.
    for format in PostFormat.allCases { #expect(!ClaudeService.linkedInShape(format).isEmpty) }
    #expect(ClaudeService.linkedInShape(.question).contains("question"))
    #expect(ClaudeService.linkedInShape(.tutorial).contains("numbered list"))
}

@Test func topicOnlyContextIsJustTheBio() {
    // A typed topic is written from the topic and the account's bio, never from repo work.
    let acc = SocialAccountProfile(platform: .linkedin, kind: .companyPage, label: "LinkedIn EasyDP", targetHandleOrUrl: "u", bio: "EasyDP is DPDP compliance software.")
    #expect(AppStateStore.topicOnlyContext(for: acc) == "Account Bio (LinkedIn EasyDP):\nEasyDP is DPDP compliance software.")
    #expect(AppStateStore.topicOnlyContext(for: nil).isEmpty)
}

@Test func typedIdeaIsTheRequiredTopic() {
    // The typed idea must lead, or the long repo context drowns it out (hooks about unrelated repos).
    let rule = ClaudeService.topicRule("  DPDP questions for anyone ")
    #expect(rule.contains("TOPIC (required)"))
    #expect(rule.contains("\"DPDP questions for anyone\""))
    #expect(rule.contains("ignore unrelated projects"))
    #expect(ClaudeService.topicLine("DPDP")?.hasPrefix("Owner's topic") == true)
    #expect(ClaudeService.topicRule("  ").isEmpty)
    #expect(ClaudeService.topicLine("") == nil)
}

@Suite("Agent ideas parsing")
struct AgentIdeasTests {
    @Test("Reads the JSON array, even with text around it")
    func parsesJson() {
        let raw = """
        Here you go:
        [{"title": "Ship notes from a week of agents", "angle": "What broke and what I kept."},
         {"title": "", "angle": "no title, dropped"},
         {"title": "Why local-first beats SaaS for builders", "angle": "Cost and control."}]
        """
        let ideas = AgentIdeas.parse(raw)
        #expect(ideas.count == 2)
        #expect(ideas[0].title == "Ship notes from a week of agents")
        #expect(ideas[1].angle == "Cost and control.")
    }

    @Test("A question back from Claude gives no ideas, not one idea per line")
    func rejectsQuestions() {
        let raw = """
        I need more context to generate relevant post topic ideas. Could you please provide:
        - Information about the builder's recent work and projects
        - Their technical expertise and focus areas
        """
        #expect(AgentIdeas.parse(raw).isEmpty)
    }

    @Test("The user prompt carries the handle, bio, topic, and says when no work was found")
    func userPromptCarriesProfile() {
        let prompt = AgentIdeas.userPrompt(handle: "@me", bio: "I build Mac apps", persona: "", topic: "Swift 6", context: "  ")
        #expect(prompt.contains("Posting as: @me"))
        #expect(prompt.contains("Bio: I build Mac apps"))
        #expect(prompt.contains("topic: Swift 6"))
        #expect(prompt.contains("(none found)"))
        #expect(!prompt.contains("Persona:"))
    }

    @Test("Every agent asks for JSON")
    func promptsAskForJson() {
        for agent in StudioAgentId.allCases {
            #expect(AgentIdeas.systemPrompt(for: agent).contains("JSON array"))
        }
    }
}
