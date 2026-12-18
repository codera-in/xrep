import SwiftUI
import XRepMacCore

/// "Interview me" on the Write screen: Claude asks about one real moment, then shows what it
/// understood (told vs guessed) and suggests post questions to pick.
struct InterviewPanel: View {
    @ObservedObject var store: AppStateStore
    let interview: PlanInterview
    @State private var answer = ""

    var body: some View {
        if interview.isSummarized { review } else { questions }
    }

    // MARK: B. questions

    private var questions: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(interview.turns.enumerated()), id: \.offset) { i, turn in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Q\(i + 1) · \(turn.question)")
                    if i == 0 { Text("Based on: \(interview.basedOn)").font(.caption2).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                if let a = turn.answer {
                    Text(a).padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 2) }
                        .padding(.leading, 20)
                } else if turn.skipped {
                    Text("Skipped").font(.caption).foregroundStyle(.secondary).padding(.leading, 24)
                }
            }
            if store.interviewBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(interview.turns.isEmpty ? "Thinking of a first question…" : "Next question…").font(.caption).foregroundStyle(.secondary)
                }
            } else if waitingForAnswer {
                TextField("Your answer, in your own words", text: $answer, axis: .vertical)
                    .lineLimit(2...5)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
            }
            HStack(spacing: 10) {
                Button("Cancel interview") { store.cancelInterview() }.buttonStyle(.link).font(.caption)
                if waitingForAnswer {
                    Button("Skip this question") { Task { await store.skipInterviewQuestion() } }
                        .buttonStyle(.link).font(.caption).disabled(store.interviewBusy)
                }
                Spacer()
                Text("Q\(max(1, interview.turns.count)) of \(AppStateStore.interviewMaxQuestions)").font(.caption).foregroundStyle(.secondary)
                Button("Enough — suggest posts") { Task { await store.finishInterview() } }
                    .disabled(store.interviewBusy || !interview.turns.contains { $0.answer != nil })
                Button("Answer →", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(store.interviewBusy || !waitingForAnswer || answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private var waitingForAnswer: Bool {
        guard let last = interview.turns.last else { return false }
        return last.answer == nil && !last.skipped
    }

    private func send() {
        let text = answer
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        answer = ""
        Task { await store.answerInterview(text) }
    }

    // MARK: C. check and pick

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                factBox(title: "✓ What you told me", color: .green) {
                    ForEach(Array((interview.told ?? []).enumerated()), id: \.offset) { i, fact in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•"); Text(fact).frame(maxWidth: .infinity, alignment: .leading)
                            Button { store.removeInterviewFact(i) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove")
                        }
                    }
                }
                factBox(title: "? What I guessed (not used unless you keep it)", color: .orange) {
                    if interview.guessed.isEmpty { Text("Nothing guessed.").foregroundStyle(.secondary) }
                    ForEach(Array(interview.guessed.enumerated()), id: \.offset) { i, guess in
                        HStack(alignment: .top, spacing: 6) {
                            Text("•"); Text(guess.text).frame(maxWidth: .infinity, alignment: .leading)
                            Button(guess.kept ? "Kept ✓" : "Keep") { store.toggleInterviewGuess(i) }.buttonStyle(.link)
                        }
                    }
                }
            }
            Text("Pick post questions (1–\(AppStateStore.interviewMaxIdeas))").font(.headline)
            ForEach(Array(interview.ideas.enumerated()), id: \.offset) { i, idea in
                Button { store.toggleInterviewIdea(i) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: idea.picked ? "checkmark.square.fill" : "square")
                            .foregroundStyle(idea.picked ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(idea.title).bold()
                            if !idea.note.isEmpty { Text(idea.note).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .background(idea.picked ? Color.accentColor.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(idea.picked ? Color.accentColor : Color.secondary.opacity(0.3)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            HStack {
                Button("Interview me again") { Task { await store.startInterview() } }.buttonStyle(.link).disabled(store.interviewBusy)
                Button("Cancel interview") { store.cancelInterview() }.buttonStyle(.link).font(.caption)
                Spacer()
                let n = interview.ideas.filter(\.picked).count
                Button("Use \(n) as angle\(n == 1 ? "" : "s") → Drafts") { Task { await store.useInterviewAngles() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(n == 0 || store.interviewBusy)
            }
        }
    }

    private func factBox<Content: View>(title: String, color: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold()).foregroundStyle(color)
            content()
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}
