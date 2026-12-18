import SwiftUI
import XRepMacCore

/// "Another…": the next image's scene, speech bubble and outfit, pre-filled with a new idea, to read
/// and edit before anything is drawn. Nothing is charged until Generate.
struct ImageBriefEditor: View {
    struct Fields: Equatable {
        let style: PostImageStyle
        var scene: String
        var quote: String
        var outfit: String
        let reaction: ComicReaction?

        init(style: PostImageStyle, brief: ImageBrief) {
            self.style = style
            scene = brief.idea
            quote = brief.quote
            outfit = brief.outfit ?? (style == .comic ? "a navy hoodie" : "")
            reaction = brief.reaction
        }

        var brief: ImageBrief {
            ImageBrief(quote: quote.trimmingCharacters(in: .whitespacesAndNewlines),
                       idea: scene.trimmingCharacters(in: .whitespacesAndNewlines),
                       reaction: reaction, outfit: style == .comic ? outfit : nil)
        }

        var ready: Bool { !brief.quote.isEmpty && (style == .quote || !brief.idea.isEmpty) }
    }

    @ObservedObject var store: AppStateStore
    let draftId: String
    @State private var fields: Fields
    let onCancel: () -> Void
    let onGenerate: (ImageBrief) -> Void
    @State private var showPrompt = false

    init(store: AppStateStore, draftId: String, fields: Fields,
         onCancel: @escaping () -> Void, onGenerate: @escaping (ImageBrief) -> Void) {
        self.store = store
        self.draftId = draftId
        _fields = State(initialValue: fields)
        self.onCancel = onCancel
        self.onGenerate = onGenerate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ImageStepsHeader(promptDone: true)
            Text("Read the prompt, change anything, then draw.").font(.caption).foregroundStyle(.secondary)
            if fields.style != .quote {
                field("Scene", text: $fields.scene, hint: "Pre-filled with a new idea. Change it or leave it.", lines: 3)
            }
            field(fields.style == .quote ? "Quote" : "Speech bubble", text: $fields.quote,
                  hint: "Max ~12 words so it fits.", lines: 2)
            if fields.style == .comic {
                field("Outfit", text: $fields.outfit,
                      hint: "Filled from the post's role (lawyer's coat, doctor's coat…). Your face always stays the same.", lines: 1)
            }
            HStack {
                Button(showPrompt ? "▾ Hide full prompt" : "▸ Show full prompt") { showPrompt.toggle() }
                    .buttonStyle(.link)
                Spacer()
                Button("Cancel", action: onCancel)
                Button(fields.style == .quote ? "Make card · free" : "Draw image · \(fields.style.priceTag)") { onGenerate(fields.brief) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!fields.ready)
            }
            if showPrompt {
                Text(store.imagePromptPreview(draftId, style: fields.style, brief: fields.brief))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4])))
                Text("Read-only. The fixed part keeps your face and the comic style consistent.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
    }

    private func field(_ label: String, text: Binding<String>, hint: String, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: text, axis: .vertical)
                .lineLimit(lines...max(lines, 5))
                .textFieldStyle(.roundedBorder)
            Text(hint).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
