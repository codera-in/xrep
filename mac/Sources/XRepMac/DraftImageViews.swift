import SwiftUI
import XRepMacCore

/// "Add image" for a draft with no image yet (LinkedIn, or X through Zernio). Sits in a card's top bar.
/// Picking a look starts step 1: Claude writes the prompt; nothing is drawn yet.
struct AddImageMenu: View {
    @ObservedObject var store: AppStateStore
    let draftId: String
    @Binding var busy: Bool

    var body: some View {
        if let d = store.drafts.first(where: { $0.id == draftId }), store.canHaveImage(d), d.imageFile == nil,
           d.zernioPostId == nil, store.imageSteps[draftId] == nil, store.imageWorking[draftId] == nil {
            Menu {
                ForEach(store.imageStyles, id: \.self) { style in
                    Button("\(style.label) · \(style.priceTag)") { run { await store.startImage(draftId, style: style) } }
                }
                if !store.hasComicCharacter {
                    Divider()
                    Button("Comic with me: create your character in Settings…") {
                        NotificationCenter.default.post(name: .xrepOpenSettings, object: nil)
                    }
                }
            } label: {
                Label("Add image", systemImage: "photo.badge.plus")
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .disabled(busy)
            .help("Pick a look: Claude writes the prompt first, you read it, then Draw image.")
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}

/// "1 Prompt · 2 Image": where a new image is.
struct ImageStepsHeader: View {
    let promptDone: Bool

    var body: some View {
        HStack(spacing: 6) {
            chip(promptDone ? "1 Prompt ✓" : "1 Prompt", color: promptDone ? .green : .accentColor)
            chip("2 Image", color: promptDone ? .accentColor : .secondary)
        }
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .overlay(Capsule().stroke(color.opacity(0.8)))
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
            Text(style == .quote ? "A few seconds · free" : "fal · usually 10–30 seconds · \(style.priceTag)")
                .font(.caption).foregroundStyle(.white.opacity(0.75))
        }
    }
}

/// Step 1 in place of the image: Claude is writing the prompt, nothing is being drawn.
struct PromptingPlaceholder: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ImageStepsHeader(promptDone: false)
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Writing the prompt…").font(.callout.bold())
                Text("Claude · a few seconds · nothing drawn yet").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 140)
            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5])))
        }
        .frame(maxWidth: 640)
    }
}

struct WorkingPlaceholder: View {
    let style: PostImageStyle
    /// Width ÷ height of the image on its way (the account's format).
    let aspect: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ImageStepsHeader(promptDone: true)
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.55))
                SpinnerLabel(style: style)
            }
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxHeight: DraftImagePreview.maxHeight)
        }
    }
}

/// The draft's image with its controls: look, ↻ Another, Remove. Read-only once scheduled.
/// A new image shows its two steps (prompt, then image) in place of the image, or under it on a remake.
struct DraftImagePreview: View {
    @ObservedObject var store: AppStateStore
    let draftId: String
    @Binding var busy: Bool

    /// Tall enough to read the image, short enough that a portrait one does not fill the screen.
    static let maxHeight: CGFloat = 480

    var body: some View {
        if let d = store.drafts.first(where: { $0.id == draftId }), store.canHaveImage(d) || d.imageFile != nil {
            let image = store.postImage(d)
            if image == nil, let working = store.imageWorking[draftId] {
                // Step 2 running for the first image: a placeholder the shape of the image.
                WorkingPlaceholder(style: working,
                                   aspect: PostImageFormat.forAccount(store.accounts.first { $0.id == d.accountId }).aspect)
            } else if image == nil, let step = store.imageSteps[draftId] {
                stepView(step)
            } else if let image {
                withImage(d, image)
            }
        }
    }

    @ViewBuilder
    private func stepView(_ step: ImageStep) -> some View {
        switch step {
        case .prompting:
            PromptingPlaceholder()
        case .editing(let style, let brief):
            ImageBriefEditor(store: store, draftId: draftId, fields: .init(style: style, brief: brief),
                             onCancel: { store.cancelImageStep(draftId) },
                             onGenerate: { edited in run { await store.drawImage(draftId, style: style, brief: edited) } })
            .id("\(style.rawValue)|\(brief.idea)|\(brief.quote)")
            .frame(maxWidth: 640)
        }
    }

    private func withImage(_ d: QueuedPostDraft, _ image: NSImage) -> some View {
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
            if d.zernioPostId == nil {
                versionStrip(d)
                if d.imageStyle == .comic { characterLine(d) }
                // Two rows so nothing wraps in a narrow card: the look, then the actions.
                Picker("", selection: Binding(
                    get: { stepStyle ?? d.imageStyle ?? .quote },
                    set: { style in run { await store.startImage(draftId, style: style) } }
                )) {
                    ForEach(store.imageStyles, id: \.self) { Text("\($0.label) · \($0.priceTag)").tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(maxWidth: 640)
                .disabled(busy || store.imageSteps[draftId] != nil)
                HStack(spacing: 12) {
                    Button {
                        run { await store.startImage(draftId, style: d.imageStyle ?? .quote, another: true) }
                    } label: {
                        Label("Another…", systemImage: "arrow.clockwise")
                    }
                    .fixedSize()
                    .help("Claude writes a new prompt for you to read and edit; nothing is drawn until Draw image")
                    Button("Remove image") { store.removePostImage(draftId) }
                        .buttonStyle(.link).fixedSize()
                    Spacer(minLength: 8)
                }
                .frame(maxWidth: 640)
                .disabled(busy || store.imageSteps[draftId] != nil)
                if let idea = d.imageIdea, d.imageStyle != .quote, store.imageSteps[draftId] == nil {
                    Text("Picture: \(idea)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if let step = store.imageSteps[draftId] {
                    stepView(step)
                }
            }
        }
    }

    /// The look of the image being made, while its steps are open.
    private var stepStyle: PostImageStyle? {
        switch store.imageSteps[draftId] {
        case .prompting(let s), .editing(let s, _): return s
        case nil: return nil
        }
    }

    /// Every image made for this draft; the blue one goes out with the post. Shown from 2 versions.
    @ViewBuilder
    private func versionStrip(_ d: QueuedPostDraft) -> some View {
        let versions = store.imageVersions(d)
        if versions.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ForEach(Array(versions.enumerated()), id: \.element.file) { n, v in
                        let using = v.file == d.imageFile
                        Button { store.useImageVersion(draftId, file: v.file) } label: {
                            VStack(spacing: 2) {
                                thumbnail(v.file)
                                    .frame(width: 46, height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .overlay(RoundedRectangle(cornerRadius: 5)
                                        .stroke(using ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: using ? 2 : 1))
                                Text(using ? "\(n + 1) · using" : "\(n + 1)").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("\(v.style.label): \(v.quote)")
                    }
                }
                Text("Versions · click one to use it").font(.caption).foregroundStyle(.secondary)
            }
            .disabled(busy)
        }
    }

    @ViewBuilder
    private func thumbnail(_ file: String) -> some View {
        if let img = NSImage(contentsOf: store.imagesDir.appendingPathComponent(file)) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
        } else {
            Color.secondary.opacity(0.2)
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
