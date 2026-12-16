import SwiftUI
import XRepMacCore

/// "Add image" for a LinkedIn draft with no image yet (post images experiment). Sits in a card's top bar.
struct AddImageMenu: View {
    @ObservedObject var store: AppStateStore
    let draftId: String
    @Binding var busy: Bool

    var body: some View {
        if let d = store.drafts.first(where: { $0.id == draftId }), d.platform == .linkedin, d.imageFile == nil, d.zernioPostId == nil {
            Menu {
                ForEach(store.imageStyles, id: \.self) { style in
                    Button("\(style.label) · \(style.costLabel)") { run { await store.makePostImage(draftId, style: style, newIdea: true) } }
                }
                if !store.hasComicCharacter {
                    Divider()
                    Button("Comic with me: create your character in Settings…") {
                        NotificationCenter.default.post(name: .xrepOpenSettings, object: nil)
                    }
                }
            } label: {
                Label(busy ? "Working…" : "Add image", systemImage: "photo.badge.plus")
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .disabled(busy)
            .help("Experiment: a quote card (free) or an illustration (fal). Goes out with the post.")
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}

/// "Drawing your comic…" with a spinner, white on the dark overlay or placeholder.
struct SpinnerLabel: View {
    let style: PostImageStyle

    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.large).tint(.white)
            Text(style == .comic ? "Drawing your comic…" : style == .quote ? "Making the quote card…" : "Drawing the illustration…")
                .font(.callout.bold()).foregroundStyle(.white)
            Text(style == .quote ? "A few seconds" : "Usually 10–30 seconds").font(.caption).foregroundStyle(.white.opacity(0.75))
        }
    }
}

struct WorkingPlaceholder: View {
    let style: PostImageStyle
    /// Width ÷ height of the image on its way (the account's format).
    let aspect: CGFloat

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.55))
            SpinnerLabel(style: style)
        }
        .aspectRatio(aspect, contentMode: .fit)
        .frame(maxHeight: DraftImagePreview.maxHeight)
    }
}

/// The draft's image with its controls: look, ↻ Another, Remove. Read-only once scheduled.
struct DraftImagePreview: View {
    @ObservedObject var store: AppStateStore
    let draftId: String
    @Binding var busy: Bool

    /// Tall enough to read the image, short enough that a portrait one does not fill the screen.
    static let maxHeight: CGFloat = 480

    var body: some View {
        if let d = store.drafts.first(where: { $0.id == draftId }), d.platform == .linkedin,
           let working = store.imageWorking[draftId], store.postImage(d) == nil {
            // First image on its way: a placeholder the shape of the image, with a spinner.
            WorkingPlaceholder(style: working,
                               aspect: PostImageFormat.forAccount(store.accounts.first { $0.id == d.accountId }).aspect)
        } else if let d = store.drafts.first(where: { $0.id == draftId }), d.platform == .linkedin, let image = store.postImage(d) {
            VStack(alignment: .leading, spacing: 6) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
                    .frame(maxHeight: Self.maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                    .overlay {
                        // Remaking: the old image stays, dimmed, under the spinner.
                        if let working = store.imageWorking[draftId] {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.45))
                                SpinnerLabel(style: working)
                            }
                        }
                    }
                if d.imageStyle == .comic, d.zernioPostId == nil {
                    characterLine(d)
                }
                if d.zernioPostId == nil {
                    // Two rows so nothing wraps in a narrow card: the look, then the actions.
                    Picker("", selection: Binding(
                        get: { d.imageStyle ?? .quote },
                        set: { style in run { await store.makePostImage(draftId, style: style) } }
                    )) {
                        ForEach(store.imageStyles, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .frame(maxWidth: 640)
                    .disabled(busy)
                    HStack(spacing: 12) {
                        Button {
                            run { await store.makePostImage(draftId, style: d.imageStyle ?? .quote, newIdea: true) }
                        } label: {
                            Label(busy ? "Working…" : "Another", systemImage: "arrow.clockwise")
                        }
                        .fixedSize()
                        .help("A new picture idea and quote")
                        Button("Remove image") { store.removePostImage(draftId) }
                            .buttonStyle(.link).fixedSize()
                        Spacer(minLength: 8)
                        Text("\((d.imageStyle ?? .quote).costLabel) per image")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    }
                    .frame(maxWidth: 640)
                    .disabled(busy)
                    if let idea = d.imageIdea, d.imageStyle != .quote {
                        Text("Picture: \(idea)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    /// A quiet note that the comic is drawn from the approved character (changed in Settings).
    @ViewBuilder
    private func characterLine(_ d: QueuedPostDraft) -> some View {
        if let character = store.comicCharacterImage() {
            HStack(spacing: 8) {
                Image(nsImage: character).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 22).clipShape(Circle())
                Text("Drawn as your character").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}
