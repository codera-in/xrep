import Foundation

/// One image made for a draft, with what it was made from, so it can be used again for free.
public struct ImageVersion: Codable, Sendable, Equatable {
    public var file: String
    public var rawFile: String?
    public var style: PostImageStyle
    public var quote: String
    public var idea: String
    public var reaction: String?
    public var outfit: String?

    public var brief: ImageBrief {
        ImageBrief(quote: quote, idea: idea, reaction: reaction.flatMap(ComicReaction.init(rawValue:)), outfit: outfit)
    }
}

/// Making an image is two steps: Claude writes the prompt, then the owner reads it and presses Draw.
public enum ImageStep: Equatable, Sendable {
    case prompting(PostImageStyle)
    case editing(PostImageStyle, ImageBrief)
}

extension AppStateStore {
    /// LinkedIn drafts, and X drafts that go out through Zernio (Chrome cannot attach an image).
    public func canHaveImage(_ draft: QueuedPostDraft) -> Bool {
        draft.platform == .linkedin || (draft.platform == .x && zernioClient(.x) != nil)
    }

    /// Step 1 for a new image in `style`: a look already made is reused for free (no steps) unless
    /// `another`; otherwise Claude writes the prompt and the editor opens with it.
    public func startImage(_ draftId: String, style: PostImageStyle, another: Bool = false) async {
        guard let draft = drafts.first(where: { $0.id == draftId }), canHaveImage(draft) else { return }
        if !another, style != draft.imageStyle, let made = imageVersions(draft).last(where: { $0.style == style }),
           let i = drafts.firstIndex(where: { $0.id == draftId }) {
            setCurrentImage(i, made)
            saveDrafts()
            statusMessage = "Using your earlier \(style.label) image · free"
            return
        }
        imageSteps[draftId] = .prompting(style)
        if let brief = await suggestImageBrief(draftId, style: style) {
            imageSteps[draftId] = .editing(style, brief)
        } else {
            imageSteps[draftId] = nil
        }
    }

    /// Step 2: draws the (possibly edited) prompt. The only step that spends on fal.
    public func drawImage(_ draftId: String, style: PostImageStyle, brief: ImageBrief) async {
        imageSteps[draftId] = nil
        await makePostImage(draftId, style: style, brief: brief)
    }

    public func cancelImageStep(_ draftId: String) { imageSteps[draftId] = nil }

    /// Versions kept per draft; past this the oldest unused one is deleted.
    public static let imageVersionLimit = 6

    /// The draft's images, oldest first. A draft from before versions has just its current image.
    public func imageVersions(_ draft: QueuedPostDraft) -> [ImageVersion] {
        if let versions = draft.imageVersions { return versions }
        guard let file = draft.imageFile, let style = draft.imageStyle else { return [] }
        return [ImageVersion(file: file, rawFile: draft.imageRawFile, style: style, quote: draft.imageQuote ?? "",
                             idea: draft.imageIdea ?? "", reaction: draft.imageReaction, outfit: draft.imageOutfit)]
    }

    /// Makes `version` the image that goes out with the post. Free: nothing is drawn.
    public func useImageVersion(_ draftId: String, file: String) {
        guard let i = drafts.firstIndex(where: { $0.id == draftId }), drafts[i].zernioPostId == nil,
              let v = imageVersions(drafts[i]).first(where: { $0.file == file }) else { return }
        setCurrentImage(i, v)
        saveDrafts()
    }

    func setCurrentImage(_ i: Int, _ v: ImageVersion) {
        drafts[i].imageFile = v.file
        drafts[i].imageRawFile = v.rawFile
        drafts[i].imageStyle = v.style
        drafts[i].imageQuote = v.quote
        drafts[i].imageIdea = v.idea
        drafts[i].imageReaction = v.style == .comic ? v.reaction : nil
        drafts[i].imageOutfit = v.style == .comic ? v.outfit : nil
    }

    /// Adds a new image as the current one; past the limit, drops the oldest unused version and its files.
    func addImageVersion(_ i: Int, _ v: ImageVersion) {
        var versions = imageVersions(drafts[i])
        versions.append(v)
        while versions.count > Self.imageVersionLimit, let old = versions.firstIndex(where: { $0.file != v.file }) {
            deleteImageFiles(versions.remove(at: old))
        }
        drafts[i].imageVersions = versions
        setCurrentImage(i, v)
    }

    func deleteImageFiles(_ v: ImageVersion) {
        for f in [v.file, v.rawFile].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: imagesDir.appendingPathComponent(f))
        }
    }

    /// Once the draft is scheduled, the images it does not use are deleted.
    public func pruneImageVersions(_ draftId: String) {
        guard let i = drafts.firstIndex(where: { $0.id == draftId }) else { return }
        let versions = imageVersions(drafts[i])
        for v in versions where v.file != drafts[i].imageFile { deleteImageFiles(v) }
        drafts[i].imageVersions = versions.filter { $0.file == drafts[i].imageFile }
    }

    /// A new idea for the next image, for the owner to read and edit before anything is drawn.
    /// Costs one short Claude call; fal is not called.
    public func suggestImageBrief(_ draftId: String, style: PostImageStyle) async -> ImageBrief? {
        guard let draft = drafts.first(where: { $0.id == draftId }),
              let account = accounts.first(where: { $0.id == draft.accountId }) else { return nil }
        do {
            let avoid = Array(Set(imageVersions(draft).map(\.idea) + [draft.imageIdea].compactMap { $0 })).sorted()
            return try await imageBriefWriter(draft.postText, account, avoid, style == .comic, self)
        } catch {
            statusMessage = error.localizedDescription
            return nil
        }
    }

    /// Exactly what would go to the image model for this brief (read-only in the editor).
    public func imagePromptPreview(_ draftId: String, style: PostImageStyle, brief: ImageBrief) -> String {
        let account = drafts.first { $0.id == draftId }.flatMap { d in accounts.first { $0.id == d.accountId } }
        switch style {
        case .quote:
            return "Made on the Mac, no image model: the speech-bubble line on a card."
        case .comic:
            return FalClient.comicPrompt(brief.idea, reaction: brief.reaction, outfit: brief.outfit,
                                         format: PostImageFormat.forAccount(account))
                + "\n\nThe speech bubble is added on the Mac afterwards, so its words are spelled right."
        case .illustration, .illustrationQuote:
            return FalClient.prompt(brief.idea)
        }
    }
}
