import Foundation
import Testing
@testable import XRepMacCore

@Suite("Claude's post JSON is read even when the post has unescaped quotes")
struct PostJSONParseTests {
    /// The Dec 17 2026 draft: a quoted question inside postText broke strict JSON.
    static let broken = #"""
    {
      "title": "What happens if you miss the May 2027 deadline?",
      "postText": "We built EasyDP because we kept hearing the same question: "What if I don't comply with DPDP by May 2027?"\n\nThe honest answer: penalties are steep.\n\n#DPDP #Compliance"
    }
    """#

    @Test("Valid JSON: title and post, trimmed")
    func strict() throws {
        let p = try #require(ClaudeService.parsePostJSON(#"Here: {"title":"Angle","postText":"  Line one.\nLine two.  "}"#))
        #expect(p.title == "Angle")
        #expect(p.postText == "Line one.\nLine two.")
    }

    @Test("Unescaped quotes inside the post: post recovered, \\n turned into line breaks")
    func lenient() throws {
        let p = try #require(ClaudeService.parsePostJSON(Self.broken))
        #expect(p.title == "What happens if you miss the May 2027 deadline?")
        #expect(p.postText.hasPrefix("We built EasyDP because"))
        #expect(p.postText.contains(#""What if I don't comply with DPDP by May 2027?""#))
        #expect(p.postText.contains("\n\nThe honest answer"))
        #expect(p.postText.hasSuffix("#DPDP #Compliance"))
        #expect(!p.postText.contains(#"\n"#))
    }

    @Test("Markdown is removed: LinkedIn shows it as literal symbols")
    func plainText() {
        // From the Dec 17 lawyer draft.
        let md = """
        **1. How long do you keep it?** You must decide upfront.
        Timestamped audit logs show *who* opened *what* and *when*.
        **The fix:** Start now.
        ## Free step
        Use `easydp.in` today.
        """
        let plain = ClaudeService.plainPostText(md)
        #expect(plain == """
        1. How long do you keep it? You must decide upfront.
        Timestamped audit logs show who opened what and when.
        The fix: Start now.
        Free step
        Use easydp.in today.
        """)
        // Left alone: hashtags, ₹ amounts, arrows, maths, a lone asterisk, snake_case.
        let keep = "₹250 crore → 5 * 3 = 15 * terms apply. #DPDP #IndianSMB user_id stays"
        #expect(ClaudeService.plainPostText(keep) == keep)
    }

    @MainActor
    @Test("Startup repair also removes markdown from unscheduled drafts")
    func repairMarkdown() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-md-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        var scheduled = QueuedPostDraft(accountId: "li", platform: .linkedin, format: .hotTake, title: "t", postText: "**kept** as scheduled", sourceSummary: "")
        scheduled.zernioPostId = "z"
        store.drafts = [
            QueuedPostDraft(accountId: "li", platform: .linkedin, format: .hotTake, title: "t", postText: "**The fix:** start *now*.", sourceSummary: ""),
            scheduled,
        ]
        #expect(store.repairJSONDrafts() == 1)
        #expect(store.drafts[0].postText == "The fix: start now.")
        #expect(store.drafts[1].postText == "**kept** as scheduled")
    }

    @Test("A reply cut off at the token limit keeps the post up to its last full sentence")
    func truncated() throws {
        let raw = "{\n  \"title\": \"Dental clinic DPDP audit\",\n  " + #""postText": "Your clinic holds patient data.\n\n1. START HERE: list it.\n\nRule 3 requires a written notice befo"#
        let p = try #require(ClaudeService.parsePostJSON(raw))
        #expect(p.title == "Dental clinic DPDP audit")
        #expect(p.postText == "Your clinic holds patient data.\n\n1. START HERE: list it.")
    }

    @Test("Plain text is not mistaken for JSON")
    func plain() {
        #expect(ClaudeService.parsePostJSON("Just a post with no JSON.") == nil)
    }

    @MainActor
    @Test("Startup repair fixes raw-JSON drafts, leaves scheduled ones and normal ones alone")
    func repair() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-repair-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        func draft(_ text: String, scheduled: Bool = false) -> QueuedPostDraft {
            var d = QueuedPostDraft(accountId: "li", accountLabel: "LinkedIn EasyDP", platform: .linkedin, format: .hotTake,
                                    title: "t", postText: text, sourceSummary: "")
            if scheduled { d.zernioPostId = "z1" }
            return d
        }
        store.drafts = [draft(Self.broken), draft("A normal post."), draft(Self.broken, scheduled: true)]
        #expect(store.repairJSONDrafts() == 1)
        #expect(store.drafts[0].postText.hasPrefix("We built EasyDP"))
        #expect(store.drafts[1].postText == "A normal post.")
        #expect(store.drafts[2].postText == Self.broken)
        #expect(store.repairJSONDrafts() == 0)
    }
}
