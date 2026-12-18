import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Write: Interview me", .serialized)
struct PlanInterviewTests {
    /// A store with one LinkedIn page, fake angle and post writers, and a fake interviewer that
    /// records what it was shown.
    private func makeStore() -> (AppStateStore, URL, SocialAccountProfile, Box) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-interview-\(UUID().uuidString)")
        let store = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        var page = SocialAccountProfile(platform: .linkedin, kind: .personal, label: "LinkedIn Me", targetHandleOrUrl: "u", bio: "")
        page.postTimes = ["09:30"]
        store.accounts.append(page)
        store.plan.accountIds = [page.id]
        store.plan.days = 1
        store.angleWriter = { _, _, count, avoid, _ in
            (0..<count).map { (angle: "source angle \($0 + 1) avoiding \(avoid.count)", style: PostFormat.tutorial) }
        }
        store.planPostWriter = { _, _, idea, _, _ in (title: "t", postText: idea) }
        let box = Box()
        store.interviewWriter = InterviewWriter(
            nextQuestion: { interview, _ in
                box.transcripts.append(AppStateStore.interviewTranscript(interview))
                return "Question \(interview.turns.count + 1)?"
            },
            summarize: { interview, _ in
                box.summarized = interview
                return (told: ["The sync read the page too early"], guessed: ["It took hours to find"],
                        ideas: [(title: "Loaded is not ready", note: "From: Q1"), (title: "The broken-button bug", note: "From: Q2")])
            }
        )
        return (store, tmp, page, box)
    }

    final class Box: @unchecked Sendable {
        var transcripts: [String] = []
        var summarized: PlanInterview?
    }

    @Test("Asks one question at a time, about the topic, and keeps the answers with the plan")
    func asksAndSaves() async throws {
        let (store, tmp, _, box) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.plan.topic = "the bookmark sync bug"

        await store.startInterview()
        #expect(store.plan.interview?.basedOn == "your topic")
        #expect(store.plan.interview?.turns.map(\.question) == ["Question 1?"])
        #expect(box.transcripts[0].contains("the bookmark sync bug"))

        await store.answerInterview("It said 0 scanned")
        #expect(store.plan.interview?.turns.count == 2)
        #expect(box.transcripts[1].contains("A1: It said 0 scanned"))

        // A reopened app finds the interview where it was.
        let reopened = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        #expect(reopened.plan.interview?.turns.first?.answer == "It said 0 scanned")
    }

    @Test("Skipping moves on; after the last question it sums up on its own")
    func skipAndLimit() async throws {
        let (store, tmp, _, box) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.startInterview()
        await store.answerInterview("a1")
        await store.skipInterviewQuestion()
        await store.answerInterview("a3")
        #expect(box.summarized == nil)
        await store.answerInterview("a4")
        #expect(store.plan.interview?.turns.count == AppStateStore.interviewMaxQuestions)
        #expect(box.summarized?.turns[1].skipped == true)
        #expect(store.plan.interview?.isSummarized == true)
        #expect(store.plan.interview?.ideas.map(\.picked) == [true, false])
    }

    @Test("Enough drops the open question and needs at least one answer")
    func enoughEarly() async throws {
        let (store, tmp, _, box) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.startInterview()
        await store.finishInterview()
        #expect(box.summarized == nil)
        #expect(store.plan.interview?.isSummarized == false)

        await store.answerInterview("a1")
        await store.finishInterview()
        #expect(box.summarized?.turns.count == 1)
    }

    @Test("Picked questions become angles; drafts get only told facts plus kept guesses")
    func anglesCarryFacts() async throws {
        let (store, tmp, _, _) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.startInterview()
        await store.answerInterview("a1")
        await store.finishInterview()

        // A guess not kept stays out of the draft.
        store.toggleInterviewIdea(1)
        await store.useInterviewAngles()
        #expect(store.plan.interview == nil)
        #expect(store.plan.rows.map(\.angle) == ["Loaded is not ready", "The broken-button bug"])
        #expect(store.plan.topic == "Loaded is not ready")

        await store.writePlanDrafts()
        let text = try #require(store.drafts.first?.postText)
        #expect(text.contains("Facts the owner confirmed"))
        #expect(text.contains("The sync read the page too early"))
        #expect(!text.contains("It took hours to find"))
    }

    @Test("A kept guess and a removed fact change what drafts may use")
    func keepAndRemove() async throws {
        let (store, tmp, _, _) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.startInterview()
        await store.answerInterview("a1")
        await store.finishInterview()
        store.toggleInterviewGuess(0)
        store.removeInterviewFact(0)
        #expect(store.plan.interview?.confirmedFacts == ["It took hours to find"])
    }

    @Test("A multi-day plan fills the other days from Ideas from, avoiding the interview angles")
    func multiDay() async throws {
        let (store, tmp, _, _) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        store.plan.days = 7
        store.plan.topic = "building xrep"
        await store.startInterview()
        await store.answerInterview("a1")
        await store.finishInterview()
        await store.useInterviewAngles()
        #expect(store.plan.rows.count == 7)
        #expect(store.plan.rows.filter { $0.facts != nil }.count == 1)
        #expect(store.plan.rows.filter { $0.angle.hasPrefix("source angle") && $0.angle.hasSuffix("avoiding 1") }.count == 6)
        #expect(store.plan.topic == "building xrep")
    }

    @Test("Claude's summary JSON is read; junk is refused")
    func parsesSummary() {
        let raw = #"Sure: {"told":["a"," "],"guessed":["b"],"ideas":[{"title":"T","note":"From: Q1"},{"note":"no title"}]}"#
        let parsed = AppStateStore.parseInterviewSummary(raw)
        #expect(parsed?.told == ["a"])
        #expect(parsed?.guessed == ["b"])
        #expect(parsed?.ideas.map(\.title) == ["T"])
        #expect(AppStateStore.parseInterviewSummary("no json") == nil)
    }
}
