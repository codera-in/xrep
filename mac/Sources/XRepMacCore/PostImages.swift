import AppKit
import Foundation
import SwiftUI
import Vision

/// Post images experiment (LinkedIn drafts on Write). Three looks, compared on real posts for a few
/// weeks: a quote card made on the Mac, a cheap flat illustration, and a better illustration with the
/// quote set beside it. Image models garble words, so any text is always drawn by the Mac.
public enum PostImageStyle: String, Codable, CaseIterable, Sendable {
    case quote
    case illustration
    case illustrationQuote = "illustration_quote"
    /// A 2D comic panel with a cartoon of the owner, drawn from their photo. Accounts with photos only.
    case comic

    public var label: String {
        switch self {
        case .quote: return "Quote card"
        case .illustration: return "Illustration"
        case .illustrationQuote: return "Illustration + quote"
        case .comic: return "Comic with me"
        }
    }

    /// fal.ai's price per image. The quote card is made on the Mac.
    public var falUsd: Double {
        switch self {
        case .quote: return 0
        case .illustration: return 0.003
        case .illustrationQuote, .comic: return 0.04
        }
    }

    /// The looks on offer: Comic with me needs the owner's photos.
    public static func available(hasCharacter: Bool) -> [PostImageStyle] {
        allCases.filter { $0 != .comic || hasCharacter }
    }

    public var costLabel: String { falUsd == 0 ? "free" : String(format: "~$%.3f", falUsd) }

    /// The short price on each look in the picker: "free", "$0.003", "$0.04".
    public var priceTag: String {
        if falUsd == 0 { return "free" }
        let cents = String(format: "$%.3f", falUsd)
        return cents.hasSuffix("0") ? String(cents.dropLast()) : cents
    }

    /// The fal model: FLUX schnell (cheapest) or Recraft V3 in its digital-illustration style.
    var falModel: String? {
        switch self {
        case .quote: return nil
        case .illustration: return "fal-ai/flux/schnell"
        case .illustrationQuote: return "fal-ai/recraft/v3/text-to-image"
        case .comic: return "fal-ai/nano-banana/edit"
        }
    }
}

public enum PostImageError: LocalizedError {
    case noFalKey, badResponse, renderFailed, noPhoto, noCharacter
    public var errorDescription: String? {
        switch self {
        case .noPhoto: return "Add a photo of yourself in Settings → Your photos for comics."
        case .noCharacter: return "Create your comic character in Settings first."
        case .noFalKey: return "Add the fal key in Settings → Keys for illustrations."
        case .badResponse: return "fal returned no image."
        case .renderFailed: return "Could not draw the image."
        }
    }
}

/// The image's shape, chosen per account: what each platform's feed shows largest.
public enum PostImageFormat: String, Sendable {
    /// LinkedIn: 4:5 portrait takes the most room in the feed, above all on phones.
    case portrait
    /// X: 16:9 landscape, shown uncropped in the timeline.
    case landscape

    public static func forAccount(_ account: SocialAccountProfile?) -> PostImageFormat {
        account?.platform == .x ? .landscape : .portrait
    }

    public var size: CGSize { self == .portrait ? CGSize(width: 1080, height: 1350) : CGSize(width: 1600, height: 900) }
    public var aspect: CGFloat { size.width / size.height }
    var falAspect: String { self == .portrait ? "4:5" : "16:9" }
    var falSize: String { self == .portrait ? "portrait_4_3" : "landscape_16_9" }
}

/// fal.ai's synchronous API: POST https://fal.run/<model>, then download the image it links to.
public struct FalClient: Sendable {
    public static let keyName = "falApiKey"
    let apiKey: String
    let transport: ZernioClient.Transport

    public init(apiKey: String, transport: @escaping ZernioClient.Transport) {
        self.apiKey = apiKey
        self.transport = transport
    }

    /// The text-free picture for an idea. For a comic, `character` is the owner's approved caricature
    /// (JPEG): the identity every comic is drawn from.
    public func illustrate(_ idea: String, style: PostImageStyle, character: Data? = nil,
                           reaction: ComicReaction? = nil, outfit: String? = nil, format: PostImageFormat = .portrait) async throws -> Data {
        guard let model = style.falModel else { throw PostImageError.badResponse }
        var body: [String: Any]
        switch style {
        case .comic:
            guard let character else { throw PostImageError.noCharacter }
            body = ["prompt": Self.comicPrompt(idea, reaction: reaction, outfit: outfit, format: format), "image_urls": [Self.dataURI(character)],
                    "aspect_ratio": format.falAspect, "num_images": 1, "output_format": "png"]
        case .illustrationQuote:
            body = ["prompt": Self.prompt(idea), "image_size": format.falSize, "style": "digital_illustration"]
        default:
            body = ["prompt": Self.prompt(idea), "image_size": format.falSize, "num_images": 1]
        }
        guard let img = try await run(model, try JSONSerialization.data(withJSONObject: body)).first else { throw PostImageError.badResponse }
        return img
    }

    /// `count` caricature options of the owner from their photos, to approve one as the comic character.
    /// One request per option, all at once: faster than one big request, and one failure only loses one.
    public func caricatures(faces: [Data], count: Int = 4) async throws -> [Data] {
        guard !faces.isEmpty else { throw PostImageError.noPhoto }
        let body: [String: Any] = ["prompt": Self.caricaturePrompt(photos: faces.count), "image_urls": faces.map(Self.dataURI),
                                   "aspect_ratio": PostImageFormat.portrait.falAspect, "num_images": 1, "output_format": "png"]
        let model = PostImageStyle.comic.falModel!
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        var images: [Data] = []
        var firstError: Error?
        await withTaskGroup(of: Result<Data?, Error>.self) { group in
            for _ in 0..<count {
                group.addTask {
                    do { return .success(try await self.run(model, bodyData).first) } catch { return .failure(error) }
                }
            }
            for await result in group {
                switch result {
                case .success(let image): if let image { images.append(image) }
                case .failure(let error): if firstError == nil { firstError = error }
                }
            }
        }
        if images.isEmpty { throw firstError ?? PostImageError.badResponse }
        return images
    }

    static func dataURI(_ jpeg: Data) -> String { "data:image/jpeg;base64,\(jpeg.base64EncodedString())" }

    /// fal draws while the request waits; a drawing with reference photos can pass a minute.
    static let requestTimeout: TimeInterval = 180

    /// POSTs to a model and downloads every image it returns.
    private func run(_ model: String, _ body: Data) async throws -> [Data] {
        var req = URLRequest(url: URL(string: "https://fal.run/\(model)")!, timeoutInterval: Self.requestTimeout)
        req.httpMethod = "POST"
        req.setValue("Key \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (data, status) = try await transport(req)
        guard (200..<300).contains(status) else {
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let msg = (obj?["detail"] as? String) ?? (obj?["message"] as? String) ?? String(decoding: data.prefix(160), as: UTF8.self)
            throw ZernioError.http(status, "fal: \(msg)")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urls = (obj["images"] as? [[String: Any]])?.compactMap({ ($0["url"] as? String).flatMap(URL.init(string:)) }), !urls.isEmpty else {
            throw PostImageError.badResponse
        }
        var images: [Data] = []
        for url in urls {
            let (img, imgStatus) = try await transport(URLRequest(url: url))
            guard (200..<300).contains(imgStatus), NSImage(data: img) != nil else { throw PostImageError.badResponse }
            images.append(img)
        }
        return images
    }

    /// One house style for the character and every comic, so the series looks like one series.
    static let comicStyle = "Caricature graphic novel style: head slightly larger than life, the person's distinctive features gently exaggerated, clean ink lines, soft cel shading, colours drawn from deep navy, teal, warm orange and cream, single panel. No text, no letters, no speech bubbles, no logos."

    /// What the owner wears when speaking as themselves.
    static let ownOutfit = "a navy hoodie"

    /// The options to approve once: the owner as a friendly caricature, from their photos.
    static func caricaturePrompt(photos: Int) -> String {
        let refs = photos == 1 ? "The image is a photo of a person." : "The \(photos) images are photos of the same person."
        return "\(refs) Draw them as a friendly caricature character: head and shoulders, facing the viewer, warm confident smile, wearing \(ownOutfit). Gently exaggerate their most distinctive features (hairline, beard shape, eyebrows, smile, face shape) so they are instantly recognisable; keep their skin tone and age. \(comicStyle) Plain cream background."
    }

    /// Every comic draws the approved character: same identity, new expression and scene. With an
    /// `outfit`, the line speaks as someone else (a clinic doctor, a shop owner), so the character is
    /// dressed for that role; the face never changes.
    static func comicPrompt(_ scene: String, reaction: ComicReaction? = nil, outfit: String? = nil, format: PostImageFormat = .portrait) -> String {
        let role = outfit.map(ImageBrief.cleanOutfit).flatMap { $0.isEmpty ? nil : $0 }
        let who = role.map {
            "The image is the person's approved caricature character. Draw this exact person, instantly recognisable: the same face, features, hairline, beard, skin tone and drawing style. In this panel they play a role, so change ONLY their clothes: they wear \($0), not the hoodie."
        } ?? "The image is the person's approved caricature character. Draw this exact character, instantly recognisable: the same face, features, hairline, beard, skin tone, drawing style, wearing \(ownOutfit)."
        let face = (reaction?.pose).map {
            " CHANGE the expression completely: \($0). Comic-book reaction panel energy: the expression strongly exaggerated, eyebrows, eyes and mouth pushed far past normal, readable at thumbnail size. Do NOT copy the calm expression from the reference image. Always a likeable expert: never angry, hostile or glaring at the viewer."
        } ?? ""
        let shot = "Medium close-up: waist up, the face large and clearly visible; the things that show the topic clearly drawn right beside the person, with simple shapes; uncluttered background. Absolutely no words, letters or labels anywhere, including on objects, screens and signs."
        let room = format == .portrait
            ? "The person in the lower part of the frame; the top quarter plain background with nothing in it."
            : "The person on the left side of the frame; the right third plain background with nothing in it."
        return "\(who)\(face) Scene: \(scene). \(shot) \(comicStyle) \(room)"
    }

    /// Always flat, simple and text-free, whatever the idea says.
    static func prompt(_ idea: String) -> String {
        "\(idea). Flat 2D editorial illustration, minimal, clean shapes, only these colours: deep navy, teal, warm orange and cream, plenty of empty space, no text, no letters, no logos, no realistic faces."
    }
}

/// The comic character's big expression, picked by Claude from the post's point. Exaggerated but
/// credible: a sharp explainer, not a meme page.
public enum ComicReaction: String, CaseIterable, Sendable {
    case shocked, facepalm, eyeroll, triumphant, alarmed, sceptical, mindblown, determined

    /// When Claude should pick it (shown to Claude).
    var when: String {
        switch self {
        case .shocked: return "a costly mistake people make"
        case .facepalm: return "an obvious thing people keep ignoring"
        case .eyeroll: return "a tired excuse or bad advice"
        case .triumphant: return "a fix, a win or the right way"
        case .alarmed: return "a warning, a risk, a fine or a deadline"
        case .sceptical: return "a myth or a claim to question"
        case .mindblown: return "a surprising fact or insight"
        case .determined: return "a call to act or a plan"
        }
    }

    /// The face and body fal should draw.
    var pose: String {
        switch self {
        case .shocked: return "jaw dropped, eyes wide, both hands on head in disbelief"
        case .facepalm: return "palm pressed to forehead, eyes shut, exasperated"
        case .eyeroll: return "eyes rolled up, flat unimpressed half-smile, head tilted"
        case .triumphant: return "big confident grin, thumbs up toward the viewer"
        case .alarmed: return "wide-eyed alarm, eyebrows raised high, pointing urgently at a red warning sign"
        case .sceptical: return "one eyebrow raised high, arms crossed, a knowing 'really?' look"
        case .mindblown: return "astonished open mouth, hands spreading out from the temples"
        case .determined: return "confident knowing half-smile, one eyebrow slightly raised, rolling up a sleeve, ready to fix it"
        }
    }
}

/// What the picture says, written by Claude from the post: one short line and one visual metaphor
/// (for a comic, a scene and the character's reaction).
public struct ImageBrief: Sendable, Equatable {
    public let quote: String
    public let idea: String
    public let reaction: ComicReaction?
    /// What the character wears when the line speaks as someone else (a clinic doctor); nil when the
    /// owner speaks as themselves (the navy hoodie).
    public let outfit: String?
    public init(quote: String, idea: String, reaction: ComicReaction? = nil, outfit: String? = nil) {
        self.quote = quote
        self.idea = idea
        self.reaction = reaction
        let clean = outfit.map(Self.cleanOutfit) ?? ""
        self.outfit = clean.isEmpty ? nil : clean
    }

    /// When Claude leaves the outfit empty but the scene names a role ("A lawyer sits at a desk"),
    /// the role's usual clothes, so the character never plays a lawyer in a hoodie (Dec 17 2026).
    static let roleOutfits: [(words: [String], outfit: String)] = [
        (["lawyer", "advocate", "attorney", "legal practice", "law firm"], "black lawyer's coat with a white neck band"),
        (["doctor", "clinic", "hospital", "physician", "dentist"], "white doctor's coat with a stethoscope"),
        (["nurse"], "nurse's scrubs"),
        (["chartered accountant", "accountant", "ca firm"], "formal shirt and blazer with a calculator in hand"),
        (["teacher", "school", "principal", "tutor"], "formal shirt with a lanyard ID card"),
        (["shopkeeper", "my shop", "store owner", "kirana"], "shopkeeper's apron over a shirt"),
        (["chef", "restaurant", "cafe owner"], "white chef's jacket"),
        (["pharmacist", "pharmacy", "chemist"], "white pharmacist's coat"),
        (["hr manager", "hr team", "recruiter"], "smart office shirt with an ID badge"),
    ]

    static func roleOutfit(in text: String) -> String? {
        let lower = text.lowercased()
        return roleOutfits.first { role in role.words.contains { lower.range(of: "\\b\($0)", options: .regularExpression) != nil } }?.outfit
    }

    /// Longest outfit description sent to the image model.
    static let outfitMaxChars = 80

    /// One short clothing phrase: no quotes or line breaks; "none"/"own"/hoodie answers mean the owner's own.
    static func cleanOutfit(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”.").union(.whitespaces))
        let lower = text.lowercased()
        if ["", "none", "null", "own", "default", "n/a"].contains(lower) || lower.contains("hoodie") { return "" }
        return String(text.prefix(outfitMaxChars))
    }
}

public typealias ImageBriefWriter = @MainActor (_ post: String, _ account: SocialAccountProfile, _ avoid: [String], _ comic: Bool, _ store: AppStateStore) async throws -> ImageBrief

extension ClaudeService {
    public static func imageBrief(apiKey: String, model: String, post: String, account: SocialAccountProfile, avoid: [String], comic: Bool = false, recentReactions: [ComicReaction] = []) async throws -> (brief: ImageBrief, inputTokens: Int, outputTokens: Int) {
        let ideaRule = comic
            ? """
            idea: ONE comic moment in one sentence: the author ("the person"), waist up, reacting to the post's point, with the post's SUBJECT shown literally beside them so the picture makes sense on its own.
            Name what to draw: if the post is about AI agents, draw several small cartoon robot agents (e.g. dumping piles of data on the desk); a fine, a fine notice; consent, a consent form; a deadline, a big clock or calendar; a breach, an open padlock with files flying out.
            2–3 concrete objects or small characters, not a diagram, chart, screen or slide. No other recognisable real people. No text in the picture.
            quote: what the person actually SAYS in that moment, reacting to what is in the picture: first person, conversational, specific, at most 12 words.
            It must make sense to someone who has not read the post, and make them want to read it. Not a slogan, command, motto or headline.
            Good: "*Five agents.* 500 data points. Still no decision." / "My agents found everything. Except *what I should do.*" / "*₹250 crore.* For a missing consent box?!"
            Bad: "Decision criteria first. Agents second. Full stop." / "Trust is the new currency."
            Wrap the 1–3 most important words in *asterisks*.
            reaction: the person's big expression, ONE of: \(ComicReaction.allCases.map { "\($0.rawValue) (\($0.when))" }.joined(separator: ", ")).\(recentReactions.isEmpty ? "" : " Not these, used recently: \(recentReactions.map(\.rawValue).joined(separator: ", ")).")
            outfit: when the idea OR the quote casts the person as someone other than the author (a lawyer at their desk, "my clinic" = a clinic doctor, "my shop" = a shopkeeper, "my school" = a teacher), what that role wears, in at most 10 words, e.g. "white doctor's coat with a stethoscope" or "black lawyer's coat with a white neck band". Use "" only when the person is the author themselves (a founder or builder).
            """
            : """
            idea: ONE simple visual metaphor that shows the post's point at a glance, described in one sentence for a flat 2D illustration.
            It must be concrete objects or a small scene, not a diagram, chart, flowchart, screen or slide. No text or words in the picture. No real people or logos.
            """
        let sys = """
        You choose the image for a social post by \(account.label).
        Return ONLY JSON: {"quote": "...", "idea": "..."\(comic ? ", \"reaction\": \"...\", \"outfit\": \"...\"" : "")}.
        \(comic ? "" : "quote: the post's single strongest line, at most 12 words, taken or tightened from the post. No hashtags, no emoji.")
        \(ideaRule)
        """
        let user = "POST:\n\(post)" + (avoid.isEmpty ? "" : "\n\nUse a different metaphor from these:\n" + avoid.map { "- \($0)" }.joined(separator: "\n"))
        let res = try await callText(apiKey: apiKey, model: model, systemPrompt: sys, userPrompt: user, maxTokens: 220)
        guard let brief = parseBrief(res.text) else { throw PostImageError.badResponse }
        return (brief, res.inputTokens, res.outputTokens)
    }

    static func parseBrief(_ raw: String) -> ImageBrief? {
        guard let s = raw.firstIndex(of: "{"), let e = raw.lastIndex(of: "}"), s < e,
              let obj = try? JSONSerialization.jsonObject(with: Data(raw[s...e].utf8)) as? [String: Any],
              let quote = (obj["quote"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty,
              let idea = (obj["idea"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !idea.isEmpty else { return nil }
        let outfit = (obj["outfit"] as? String).map(ImageBrief.cleanOutfit) ?? ""
        return ImageBrief(quote: quote, idea: idea, reaction: (obj["reaction"] as? String).flatMap { ComicReaction(rawValue: $0.lowercased()) },
                          outfit: outfit.isEmpty ? ImageBrief.roleOutfit(in: idea + " " + quote) : outfit)
    }
}

// MARK: drawing (size per account: see PostImageFormat)

/// The finished image. The Mac sets the quote, so words are always crisp and spelled right.
struct PostImageCanvas: View {
    let style: PostImageStyle
    let quote: String
    let footer: String
    let picture: NSImage?
    var format: PostImageFormat = .portrait
    /// The comic character's face, 0–1 across the picture (x from the left); the bubble goes beside it.
    var speaker: CGRect? = nil

    /// The whole image and the picture area inside the theme frame.
    var size: CGSize { format.size }
    static let margin: CGFloat = 22
    static let barHeight: CGFloat = 64
    var inner: CGSize { CGSize(width: size.width - 2 * Self.margin, height: size.height - Self.margin - Self.barHeight) }
    /// The theme: navy frame, cream paper, warm orange accent, teal second accent. Same on every image.
    static let ink = Color(red: 0.08, green: 0.13, blue: 0.24)      // deep navy
    static let paper = Color(red: 0.97, green: 0.95, blue: 0.90)    // cream
    static let accent = Color(red: 0.93, green: 0.55, blue: 0.24)   // warm orange
    static let teal = Color(red: 0.16, green: 0.55, blue: 0.56)

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch style {
                case .quote: quoteCard
                case .illustration: pictureOnly
                case .illustrationQuote: pictureWithQuote
                case .comic: comicPanel
                }
            }
            .frame(width: inner.width, height: inner.height)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.top, Self.margin)
            themeBar
        }
        .frame(width: size.width, height: size.height)
        .background(Self.ink)
    }

    /// The strip at the bottom of every image: the series mark, so a post is recognisable at a glance.
    private var themeBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Capsule().fill(Self.accent).frame(width: 34, height: 9)
                Capsule().fill(Self.teal).frame(width: 14, height: 9)
            }
            if !footer.isEmpty {
                Text(footer).font(.system(size: 24, weight: .bold)).foregroundStyle(Self.paper)
            }
            Spacer()
            HStack(spacing: 7) {
                Circle().fill(Self.paper.opacity(0.9)).frame(width: 9, height: 9)
                Circle().fill(Self.accent).frame(width: 9, height: 9)
                Circle().fill(Self.teal).frame(width: 9, height: 9)
            }
        }
        .padding(.horizontal, Self.margin + 10)
        .frame(height: Self.barHeight)
    }

    /// The comic picture with the Mac's speech bubble at the top, on the side away from the character's
    /// face and no wider than the room beside it, tail pointing at them; a thick panel border.
    private var comicPanel: some View {
        // No face found: the prompt put the character left (landscape) or low (portrait).
        let face = speaker ?? CGRect(x: format == .portrait ? 0.35 : 0.15, y: 0, width: 0.3, height: 0.3)
        let roomLeft = face.minX, roomRight = 1 - face.maxX
        let bubbleRight = roomRight >= roomLeft
        let room = max(roomLeft, roomRight) * inner.width - 70
        let bubbleWidth = format == .portrait ? max(room, inner.width * 0.62) : min(max(room, 320), 480)
        let drop = Self.pictureDrop(face: speaker, bubbleWidth: bubbleWidth, quote: quote, format: format, inner: inner)
        return ZStack(alignment: bubbleRight ? .topTrailing : .topLeading) {
            // The model sometimes draws the head high: the picture moves down so the bubble never covers it.
            ZStack(alignment: .top) {
                Self.paper
                filled(picture).frame(width: inner.width, height: inner.height).offset(y: drop)
            }
            .frame(width: inner.width, height: inner.height).clipped()
            VStack(alignment: bubbleRight ? .leading : .trailing, spacing: -8) {
                lettering
                    .multilineTextAlignment(.center)
                    .lineSpacing(0)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 26).padding(.vertical, 18)
                    .frame(maxWidth: bubbleWidth)
                    .background(RoundedRectangle(cornerRadius: 34).fill(.white))
                    .overlay(RoundedRectangle(cornerRadius: 34).stroke(.black, lineWidth: 6))
                    .fixedSize(horizontal: false, vertical: true)
                BubbleTail(pointsLeft: bubbleRight)
                    .frame(width: 70, height: 56)
                    .padding(bubbleRight ? .leading : .trailing, 34)
            }
            .padding(.top, 30).padding(bubbleRight ? .trailing : .leading, 36)
        }
        .frame(width: inner.width, height: inner.height)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.black, lineWidth: 10))
    }

    /// The quote without the *emphasis* marks.
    private var plainQuote: String { quote.replacingOccurrences(of: "*", with: "") }

    /// Comic lettering: bold condensed capitals, black, with the *marked* words in the theme's red-orange.
    private var lettering: Text {
        let font = Font.custom("AvenirNextCondensed-Heavy", size: Self.letteringSize(format))
        let parts = quote.uppercased()
            .replacingOccurrences(of: "—", with: " — ").replacingOccurrences(of: "  ", with: " ")
            .components(separatedBy: "*")
        var lettering = AttributedString()
        for (i, part) in parts.enumerated() {
            var run = AttributedString(part)
            run.font = font
            run.foregroundColor = i % 2 == 1 ? Self.emphasis : .black
            lettering += run
        }
        return Text(lettering)
    }

    static let emphasis = Color(red: 0.86, green: 0.27, blue: 0.13)

    static func letteringSize(_ format: PostImageFormat) -> CGFloat { format == .portrait ? 50 : 40 }

    /// Most the picture moves down; past this the bottom (desk, props) would be cut too much.
    static let maxDropShare: CGFloat = 0.3

    /// How far (in points) to move the comic picture down so the bubble ends above the head. Vision's
    /// face box stops at the brow, so the head top is taken as half a face higher (hair, forehead).
    /// Only when the bubble sits over the head (portrait, or a landscape face with no room beside it).
    static func pictureDrop(face: CGRect?, bubbleWidth: CGFloat, quote: String, format: PostImageFormat, inner: CGSize) -> CGFloat {
        guard let face else { return 0 }
        if format != .portrait, max(face.minX, 1 - face.maxX) * inner.width - 70 >= 320 { return 0 }
        let headTop = (1 - min(face.maxY + face.height * 0.5, 1)) * inner.height
        let bubbleBottom = 30 + bubbleHeight(quote, width: bubbleWidth, format: format) + 40  // top gap, bubble, tail
        return min(max(bubbleBottom - headTop, 0), inner.height * maxDropShare)
    }

    /// The bubble's height for this quote: lettering wrapped at the bubble's width, plus its padding.
    static func bubbleHeight(_ quote: String, width: CGFloat, format: PostImageFormat) -> CGFloat {
        let font = NSFont(name: "AvenirNextCondensed-Heavy", size: letteringSize(format)) ?? .boldSystemFont(ofSize: letteringSize(format))
        let text = NSAttributedString(string: quote.uppercased().replacingOccurrences(of: "*", with: ""), attributes: [.font: font])
        let box = text.boundingRect(with: CGSize(width: max(width - 52, 50), height: .greatestFiniteMagnitude),
                                    options: [.usesLineFragmentOrigin, .usesFontLeading])
        return ceil(box.height) + 36
    }

    /// The character's face in the picture (0–1, Vision's box), or the whole person if no face is
    /// found (cartoon faces usually register). Nil when neither is found.
    public static func speaker(in data: Data) -> CGRect? {
        guard let image = NSImage(data: data), let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest()
        try? VNImageRequestHandler(cgImage: cg).perform([faces, people])
        if let face = faces.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) { return face.boundingBox }
        if let person = people.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) { return person.boundingBox }
        return nil
    }

    private var quoteCard: some View {
        ZStack(alignment: .topLeading) {
            Self.paper
            Text("\u{201C}")
                .font(.system(size: 360, weight: .bold, design: .serif))
                .foregroundStyle(Self.accent.opacity(0.14))
                .offset(x: 60, y: -40)
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                Text(plainQuote)
                    .font(.system(size: 70, weight: .bold, design: .serif))
                    .foregroundStyle(Self.ink)
                    .lineSpacing(8)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: inner.width - 180, alignment: .leading)
                Rectangle().fill(Self.accent).frame(width: 90, height: 10).padding(.top, 36)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 90).padding(.vertical, 48)
        }
        .frame(width: inner.width, height: inner.height)
    }

    private var pictureOnly: some View {
        filled(picture).frame(width: inner.width, height: inner.height).clipped()
    }

    /// Landscape: quote panel left, picture right. Portrait: quote panel on top, picture below.
    private var pictureWithQuote: some View {
        let portrait = format == .portrait
        let layout = portrait ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        let panel = portrait ? CGSize(width: inner.width, height: 420) : CGSize(width: 520, height: inner.height)
        return layout {
            ZStack(alignment: .topLeading) {
                Self.paper
                VStack(alignment: .leading, spacing: 24) {
                    Rectangle().fill(Self.accent).frame(width: 70, height: 8)
                    Text(plainQuote)
                        .font(.system(size: portrait ? 52 : 46, weight: .bold, design: .serif))
                        .foregroundStyle(Self.ink)
                        .lineSpacing(4)
                        .minimumScaleFactor(0.5)
                    Spacer(minLength: 0)
                }
                .padding(48)
            }
            .frame(width: panel.width, height: panel.height)
            filled(picture)
                .frame(width: portrait ? inner.width : inner.width - panel.width, height: portrait ? inner.height - panel.height : inner.height)
                .clipped()
        }
        .frame(width: inner.width, height: inner.height)
    }

    @ViewBuilder
    private func filled(_ image: NSImage?) -> some View {
        if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            Self.paper
        }
    }
}

extension PostImageCanvas {
    /// PNG bytes of the canvas at its format's size.
    @MainActor
    func png() throws -> Data {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 1
        guard let cg = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            throw PostImageError.renderFailed
        }
        return data
    }
}

// MARK: the store side

extension AppStateStore {
    public var imagesDir: URL { baseDir.appendingPathComponent("images", isDirectory: true) }

    public var postImagesOn: Bool { config.postImagesExperiment == true }

    public func setPostImagesExperiment(_ on: Bool) {
        config.postImagesExperiment = on
        saveConfig()
    }

    // MARK: owner photos (Comic with me)

    public var facesDir: URL { baseDir.appendingPathComponent("faces", isDirectory: true) }
    public var ownerPhotos: [String] { config.ownerPhotos ?? [] }
    public var hasOwnerPhotos: Bool { !ownerPhotos.isEmpty }
    public var hasComicCharacter: Bool { comicCharacter != nil }
    public var imageStyles: [PostImageStyle] { PostImageStyle.available(hasCharacter: hasComicCharacter) }

    public func ownerPhoto(_ file: String) -> NSImage? { NSImage(contentsOf: facesDir.appendingPathComponent(file)) }

    /// Copies a photo in as a JPEG at most 1024 px on its long side (small enough to send to fal).
    @discardableResult
    public func addOwnerPhoto(from url: URL) -> Bool {
        guard ownerPhotos.count < 3, let image = NSImage(contentsOf: url), let jpeg = Self.jpeg(image, maxSide: 1024) else {
            statusMessage = ownerPhotos.count >= 3 ? "Up to 3 photos." : "Could not read that photo."
            return false
        }
        do {
            try FileManager.default.createDirectory(at: facesDir, withIntermediateDirectories: true)
            let file = "face-\(UUID().uuidString.prefix(8)).jpg"
            try jpeg.write(to: facesDir.appendingPathComponent(file))
            config.ownerPhotos = ownerPhotos + [file]
            saveConfig()
            return true
        } catch {
            statusMessage = "Could not save the photo: \(error.localizedDescription)"
            return false
        }
    }

    public func removeOwnerPhoto(_ file: String) {
        try? FileManager.default.removeItem(at: facesDir.appendingPathComponent(file))
        config.ownerPhotos = ownerPhotos.filter { $0 != file }
        saveConfig()
    }

    static func jpeg(_ image: NSImage, maxSide: CGFloat) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
        let w = Int(CGFloat(cg.width) * scale), h = Int(CGFloat(cg.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    public static let claudeImageBriefWriter: ImageBriefWriter = { post, account, avoid, comic, store in
        let res = try await ClaudeService.imageBrief(apiKey: store.secrets.value("anthropicApiKey"), model: store.config.claudeModel,
                                                     post: post, account: account, avoid: avoid, comic: comic,
                                                     recentReactions: store.recentComicReactions)
        store.recordAnthropicUsage(inputTokens: res.inputTokens, outputTokens: res.outputTokens)
        return res.brief
    }

    /// The reactions of the last few comics, so the next one differs.
    public var recentComicReactions: [ComicReaction] {
        Array(drafts.compactMap { $0.imageReaction.flatMap(ComicReaction.init(rawValue:)) }.suffix(3))
    }

    /// The draft's image as an NSImage, for the card.
    public func postImage(_ draft: QueuedPostDraft) -> NSImage? {
        draft.imageFile.flatMap { NSImage(contentsOf: imagesDir.appendingPathComponent($0)) }
    }

    /// Makes (or remakes, with a new idea) the draft's image in this style: LinkedIn drafts, and X
    /// drafts that go through Zernio. `brief` is the owner's edited prompt; it is drawn as given.
    /// Every image is kept as a version; switching back to a look already made reuses it for free.
    public func makePostImage(_ draftId: String, style: PostImageStyle, newIdea: Bool = false, brief edited: ImageBrief? = nil) async {
        guard let draft = drafts.first(where: { $0.id == draftId }), canHaveImage(draft),
              let account = accounts.first(where: { $0.id == draft.accountId }) else { return }
        if edited == nil, !newIdea, style != draft.imageStyle,
           let made = imageVersions(draft).last(where: { $0.style == style }),
           let i = drafts.firstIndex(where: { $0.id == draftId }) {
            setCurrentImage(i, made)
            saveDrafts()
            statusMessage = "Using your earlier \(style.label) image · free"
            return
        }
        imageWorking[draftId] = style
        defer { imageWorking[draftId] = nil }
        do {
            var brief: ImageBrief
            // A comic needs a scene with the person in it, so switching to or from Comic asks for a new one.
            let wasComic = draft.imageStyle == .comic
            if let edited {
                brief = edited
            } else if !newIdea, (style == .comic) == wasComic, let q = draft.imageQuote, let i = draft.imageIdea {
                brief = ImageBrief(quote: q, idea: i, reaction: draft.imageReaction.flatMap(ComicReaction.init(rawValue:)),
                                   outfit: draft.imageOutfit ?? ImageBrief.roleOutfit(in: i + " " + q))
            } else {
                statusMessage = "Choosing the picture…"
                brief = try await imageBriefWriter(draft.postText, account, [draft.imageIdea].compactMap { $0 }, style == .comic, self)
            }
            var picture: NSImage?
            var raw: Data?
            if style != .quote {
                let key = secrets.value(FalClient.keyName)
                guard !key.isEmpty else { throw PostImageError.noFalKey }
                var character: Data?
                if style == .comic {
                    // The approved caricature: the same identity in every comic.
                    character = comicCharacter.flatMap { try? Data(contentsOf: facesDir.appendingPathComponent($0)) }
                    guard character != nil else { throw PostImageError.noCharacter }
                }
                statusMessage = style == .comic ? "Drawing your comic…" : "Drawing the illustration…"
                let data = try await FalClient(apiKey: key, transport: zernioTransport)
                    .illustrate(brief.idea, style: style, character: character, reaction: brief.reaction, outfit: brief.outfit, format: PostImageFormat.forAccount(account))
                picture = NSImage(data: data)
                raw = data
                recordFalUsage(style.falUsd)
            }
            let footer = account.kind == .companyPage ? account.label.replacingOccurrences(of: "LinkedIn ", with: "") : ""
            let speaker = style == .comic ? raw.flatMap { PostImageCanvas.speaker(in: $0) } : nil
            let png = try PostImageCanvas(style: style, quote: brief.quote, footer: footer, picture: picture,
                                          format: PostImageFormat.forAccount(account), speaker: speaker).png()
            try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            let stem = "\(draftId)-\(UUID().uuidString.prefix(8))"
            let file = "\(stem).png"
            try png.write(to: imagesDir.appendingPathComponent(file))
            var rawFile: String?
            if let raw {
                rawFile = "\(stem)-raw.png"
                try raw.write(to: imagesDir.appendingPathComponent(rawFile!))
            }
            guard let i = drafts.firstIndex(where: { $0.id == draftId }) else { return }
            // The earlier image stays as a version (Dec 18 2026): the new one may be worse.
            addImageVersion(i, ImageVersion(file: file, rawFile: rawFile, style: style, quote: brief.quote, idea: brief.idea,
                                            reaction: brief.reaction?.rawValue, outfit: brief.outfit))
            saveDrafts()
            statusMessage = "Image ready · \(style.label) · \(style.costLabel)"
        } catch {
            log(level: .error, source: draft.accountLabel, message: "Image failed: \(error.localizedDescription)")
            statusMessage = error.localizedDescription
        }
    }

    public func removePostImage(_ draftId: String) {
        guard let i = drafts.firstIndex(where: { $0.id == draftId }) else { return }
        imageVersions(drafts[i]).forEach(deleteImageFiles)
        drafts[i].imageVersions = nil
        drafts[i].imageFile = nil
        drafts[i].imageRawFile = nil
        drafts[i].imageStyle = nil
        saveDrafts()
    }

    // MARK: the comic character

    public var comicCharacter: String? { config.comicCharacter }

    public func comicCharacterImage() -> NSImage? { comicCharacter.flatMap { ownerPhoto($0) } }

    /// fal price of one caricature option.
    public static let caricatureUsd = 0.04
    public static let caricatureCount = 4

    /// Draws caricature options from the owner's photos (replacing any earlier unpicked ones).
    public func createCharacterOptions() async {
        let key = secrets.value(FalClient.keyName)
        guard !key.isEmpty else { statusMessage = PostImageError.noFalKey.localizedDescription; characterError = statusMessage; return }
        let faces = ownerPhotos.compactMap { try? Data(contentsOf: facesDir.appendingPathComponent($0)) }
        guard !faces.isEmpty else { statusMessage = PostImageError.noPhoto.localizedDescription; return }
        characterBusy = true
        characterError = nil
        defer { characterBusy = false }
        statusMessage = "Drawing \(Self.caricatureCount) character options…"
        do {
            let images = try await FalClient(apiKey: key, transport: zernioTransport).caricatures(faces: faces, count: Self.caricatureCount)
            recordFalUsage(Self.caricatureUsd * Double(images.count))
            discardCharacterOptions()
            try FileManager.default.createDirectory(at: facesDir, withIntermediateDirectories: true)
            var files: [String] = []
            for data in images {
                guard let image = NSImage(data: data), let jpeg = Self.jpeg(image, maxSide: 1024) else { continue }
                let file = "option-\(UUID().uuidString.prefix(8)).jpg"
                try jpeg.write(to: facesDir.appendingPathComponent(file))
                files.append(file)
            }
            characterOptions = files
            statusMessage = "Pick the character that feels like you."
        } catch {
            log(level: .error, source: "Comic character", message: "Character options failed: \(error.localizedDescription)")
            statusMessage = error.localizedDescription
            characterError = error.localizedDescription
        }
    }

    /// Approves one option: every comic from now on is drawn from it.
    public func chooseCharacter(_ option: String) {
        guard characterOptions.contains(option) else { return }
        let file = "character-\(UUID().uuidString.prefix(8)).jpg"
        do {
            try FileManager.default.moveItem(at: facesDir.appendingPathComponent(option), to: facesDir.appendingPathComponent(file))
        } catch {
            statusMessage = "Could not save the character: \(error.localizedDescription)"
            return
        }
        characterOptions.removeAll { $0 == option }
        discardCharacterOptions()
        if let old = config.comicCharacter { try? FileManager.default.removeItem(at: facesDir.appendingPathComponent(old)) }
        config.comicCharacter = file
        saveConfig()
        statusMessage = "Character saved. Every comic is drawn from it."
    }

    public func discardCharacterOptions() {
        for f in characterOptions { try? FileManager.default.removeItem(at: facesDir.appendingPathComponent(f)) }
        characterOptions = []
    }

    public func clearComicCharacter() {
        if let old = config.comicCharacter { try? FileManager.default.removeItem(at: facesDir.appendingPathComponent(old)) }
        config.comicCharacter = nil
        saveConfig()
    }

    func recordFalUsage(_ usd: Double) {
        guard usd > 0 else { return }
        let today = Self.todayString()
        if usage.date != today {
            usage.date = today
            usage.anthropicInputTokensToday = 0
            usage.anthropicOutputTokensToday = 0
            usage.anthropicUsdToday = 0
            usage.jevEvalsToday = 0
            usage.jevUsdToday = 0
            usage.falUsdToday = 0
        }
        usage.falUsdToday = (usage.falUsdToday ?? 0) + usd
        usage.falUsd30d = (usage.falUsd30d ?? 0) + usd
        saveUsage()
    }
}

/// A speech-bubble tail: white, outlined on its two slanted sides only, so it joins the bubble cleanly.
struct BubbleTail: View {
    let pointsLeft: Bool

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let tip = CGPoint(x: pointsLeft ? 0 : w, y: h)
            let a = CGPoint(x: pointsLeft ? w * 0.3 : w * 0.7, y: 0)
            let b = CGPoint(x: pointsLeft ? w : 0, y: 0)
            ZStack {
                Path { p in p.move(to: a); p.addLine(to: tip); p.addLine(to: b); p.closeSubpath() }.fill(.white)
                Path { p in p.move(to: a); p.addLine(to: tip); p.addLine(to: b) }
                    .stroke(.black, style: StrokeStyle(lineWidth: 5, lineJoin: .round))
            }
        }
    }
}
