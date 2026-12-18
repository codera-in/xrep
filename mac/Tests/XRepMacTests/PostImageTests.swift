import AppKit
import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Post images experiment", .serialized)
struct PostImageTests {
    private func makeStore(falKey: Bool = true) -> (AppStateStore, FakeZernio, URL, QueuedPostDraft) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-img-\(UUID().uuidString)")
        let secrets = MemorySecretStore()
        secrets.set(AppStateStore.zernioLinkedInKeyName, "sk_li")
        if falKey { secrets.set(FalClient.keyName, "fal_k") }
        let store = AppStateStore(baseDir: tmp, secrets: secrets)
        let fake = FakeZernio()
        store.zernioTransport = fake.transport
        var page = SocialAccountProfile(platform: .linkedin, kind: .companyPage, label: "LinkedIn EasyDP", targetHandleOrUrl: "u")
        page.zernioAccountId = "zl-easydp"
        store.accounts.append(page)
        store.setPostImagesExperiment(true)
        var n = 0
        store.imageBriefWriter = { _, _, avoid, comic, _ in
            n += 1
            return ImageBrief(quote: "The law is the floor. Trust is the edge.", idea: "\(comic ? "comic " : "")idea \(n)\(avoid.isEmpty ? "" : " (new)")",
                              reaction: comic ? .shocked : nil)
        }
        let draft = QueuedPostDraft(accountId: page.id, accountLabel: page.label, platform: .linkedin, format: .hotTake,
                                    title: "t", postText: "Laws alone won't shift behaviour.", sourceSummary: "Plan",
                                    scheduledFor: Date().addingTimeInterval(3600))
        store.drafts.append(draft)
        return (store, fake, tmp, draft)
    }

    private func tinyPNG() throws -> Data {
        try PostImageCanvas(style: .quote, quote: "x", footer: "", picture: nil).png()
    }

    @Test("Quote card is made on the Mac: LinkedIn portrait 1080×1350 PNG, no fal call, nothing spent")
    func quoteCard() async throws {
        let (store, fake, tmp, draft) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.makePostImage(draft.id, style: .quote)
        let d = try #require(store.drafts.first)
        #expect(d.imageStyle == .quote)
        #expect(d.imageQuote == "The law is the floor. Trust is the edge.")
        let img = try #require(store.postImage(d))
        let rep = try #require(img.representations.first)
        #expect(rep.pixelsWide == 1080 && rep.pixelsHigh == 1350)
        #expect(fake.requests.isEmpty)
        #expect((store.usage.falUsdToday ?? 0) == 0)
    }

    @Test("Illustration calls fal with a flat, text-free prompt, records the cost; Another asks for a new idea")
    func illustration() async throws {
        let (store, fake, tmp, draft) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let png = try tinyPNG()
        fake.reply("POST /fal-ai/recraft/v3/text-to-image", #"{"images":[{"url":"https://v3.fal.media/files/a.png"}]}"#)
        fake.replyData("GET /files/a.png", png)
        await store.makePostImage(draft.id, style: .illustrationQuote)
        let req = try #require(fake.requests.first)
        #expect(req.url?.host == "fal.run")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Key fal_k")
        let body = try #require(JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        #expect(body["style"] as? String == "digital_illustration")
        #expect((body["prompt"] as? String)?.contains("no text") == true)
        #expect(store.drafts[0].imageStyle == .illustrationQuote)
        #expect(abs((store.usage.falUsdToday ?? 0) - 0.04) < 0.0001)
        let firstFile = store.drafts[0].imageFile

        await store.makePostImage(draft.id, style: .illustrationQuote, newIdea: true)
        #expect(store.drafts[0].imageIdea == "idea 2 (new)")
        #expect(store.drafts[0].imageFile != firstFile)
        // The earlier image is kept as a version, not deleted.
        #expect(FileManager.default.fileExists(atPath: store.imagesDir.appendingPathComponent(firstFile ?? "x").path))
    }

    @Test("Versions: old images are kept, reused for free, capped at 6, and pruned once scheduled")
    func versions() async throws {
        let (store, fake, tmp, draft) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.makePostImage(draft.id, style: .quote)
        let first = try #require(store.drafts[0].imageFile)
        await store.makePostImage(draft.id, style: .quote, newIdea: true)
        #expect(store.imageVersions(store.drafts[0]).count == 2)

        // Using the first one again: free, and it becomes the image that goes out.
        store.useImageVersion(draft.id, file: first)
        #expect(store.drafts[0].imageFile == first)
        #expect(store.drafts[0].imageIdea == "idea 1")

        // An edited brief is drawn exactly as given.
        await store.makePostImage(draft.id, style: .quote, brief: ImageBrief(quote: "My own line", idea: "my scene"))
        #expect(store.drafts[0].imageQuote == "My own line")
        #expect(store.drafts[0].imageIdea == "my scene")

        // Switching to a look already made reuses it: no new image, no Claude call.
        let illustrationPNG = try tinyPNG()
        fake.reply("POST /fal-ai/flux/schnell", #"{"images":[{"url":"https://v3.fal.media/files/b.png"}]}"#)
        fake.replyData("GET /files/b.png", illustrationPNG)
        await store.makePostImage(draft.id, style: .illustration)
        let falCalls = fake.requests.count
        await store.makePostImage(draft.id, style: .quote)
        #expect(store.drafts[0].imageQuote == "My own line")
        await store.makePostImage(draft.id, style: .illustration)
        #expect(fake.requests.count == falCalls)
        #expect(store.drafts[0].imageStyle == .illustration)

        // Capped: the oldest unused one is deleted from disk.
        for _ in 0..<4 { await store.makePostImage(draft.id, style: .quote, newIdea: true) }
        let versions = store.imageVersions(store.drafts[0])
        #expect(versions.count == AppStateStore.imageVersionLimit)
        #expect(!versions.contains { $0.file == first })
        #expect(!FileManager.default.fileExists(atPath: store.imagesDir.appendingPathComponent(first).path))

        // Scheduled: only the image that went out stays.
        let kept = try #require(store.drafts[0].imageFile)
        let dropped = versions.map(\.file).filter { $0 != kept }
        store.pruneImageVersions(draft.id)
        #expect(store.imageVersions(store.drafts[0]).map(\.file) == [kept])
        #expect(dropped.allSatisfy { !FileManager.default.fileExists(atPath: store.imagesDir.appendingPathComponent($0).path) })
    }

    @Test("Two steps: Claude writes the prompt and nothing is drawn until Draw image; a look already made skips the steps")
    func twoSteps() async throws {
        let (store, fake, tmp, draft) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.startImage(draft.id, style: .illustration)
        guard case .editing(let style, let brief) = try #require(store.imageSteps[draft.id]) else {
            Issue.record("expected the editor step"); return
        }
        #expect(style == .illustration)
        #expect(store.drafts[0].imageFile == nil)
        #expect(fake.requests.isEmpty)  // step 1 never calls fal

        // Cancel: nothing drawn, nothing spent.
        store.cancelImageStep(draft.id)
        #expect(store.imageSteps[draft.id] == nil)
        #expect((store.usage.falUsdToday ?? 0) == 0)

        // Draw: the edited prompt is what gets drawn.
        fake.reply("POST /fal-ai/flux/schnell", #"{"images":[{"url":"https://v3.fal.media/files/c.png"}]}"#)
        fake.replyData("GET /files/c.png", try tinyPNG())
        let edited = ImageBrief(quote: brief.quote, idea: "a calendar with one circled day")
        await store.drawImage(draft.id, style: .illustration, brief: edited)
        #expect(store.drafts[0].imageIdea == "a calendar with one circled day")
        let body = try #require(JSONSerialization.jsonObject(with: fake.requests.first?.httpBody ?? Data()) as? [String: Any])
        #expect((body["prompt"] as? String)?.hasPrefix("a calendar with one circled day") == true)

        // Quote card, then back to Illustration: the earlier image, with no steps.
        await store.startImage(draft.id, style: .quote)
        guard case .editing(.quote, let q) = try #require(store.imageSteps[draft.id]) else { Issue.record("expected editor"); return }
        await store.drawImage(draft.id, style: .quote, brief: q)
        await store.startImage(draft.id, style: .illustration)
        #expect(store.imageSteps[draft.id] == nil)
        #expect(store.drafts[0].imageStyle == .illustration)
        // Another… always writes a new prompt, even for the current look.
        await store.startImage(draft.id, style: .illustration, another: true)
        #expect(store.imageSteps[draft.id] != nil)
    }

    @Test("X drafts get images when they go through Zernio (wide 16:9), never when Chrome sends them")
    func xImages() async throws {
        let (store, _, tmp, _) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let xAccount = SocialAccountProfile(platform: .x, kind: .personal, label: "X · Personal", targetHandleOrUrl: "me")
        store.accounts.append(xAccount)
        let x = QueuedPostDraft(accountId: xAccount.id, platform: .x, format: .question, title: "t", postText: "hi", sourceSummary: "")
        store.drafts.append(x)
        #expect(!store.canHaveImage(x))  // no X Zernio key: Chrome posts it, no image
        await store.makePostImage(x.id, style: .quote)
        #expect(store.drafts[1].imageFile == nil)

        store.secrets.set(AppStateStore.zernioKeyName, "sk_x")
        #expect(store.canHaveImage(x))
        await store.makePostImage(x.id, style: .quote)
        let img = try #require(store.postImage(store.drafts[1]))
        let rep = try #require(img.representations.first)
        #expect(rep.pixelsWide == 1600 && rep.pixelsHigh == 900)
    }

    @Test("A head drawn high moves the comic picture down so the bubble never covers the face")
    func bubbleClearsFace() {
        let inner = PostImageCanvas(style: .comic, quote: "x", footer: "", picture: nil).inner
        let quote = "*Forty parents* read one child's marks. School forgot to ask the *one* who can say yes."
        let width = inner.width * 0.62
        // The Dec 18 image: face (Vision box, origin bottom-left) in the upper half, centred.
        let high = CGRect(x: 0.4, y: 0.62, width: 0.2, height: 0.16)
        let drop = PostImageCanvas.pictureDrop(face: high, bubbleWidth: width, quote: quote, format: .portrait, inner: inner)
        #expect(drop > 0)
        let headTop = (1 - (high.maxY + high.height * 0.5)) * inner.height + drop
        let bubbleBottom = 30 + PostImageCanvas.bubbleHeight(quote, width: width, format: .portrait) + 40
        #expect(bubbleBottom <= headTop + 0.5)
        // Head low, as the prompt asks: the picture stays put.
        let low = CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.16)
        #expect(PostImageCanvas.pictureDrop(face: low, bubbleWidth: width, quote: quote, format: .portrait, inner: inner) == 0)
        // Never more than the cap, however high the head.
        let top = CGRect(x: 0.4, y: 0.84, width: 0.2, height: 0.16)
        #expect(PostImageCanvas.pictureDrop(face: top, bubbleWidth: width, quote: quote, format: .portrait, inner: inner)
                <= inner.height * PostImageCanvas.maxDropShare)
    }

    @Test("The prompt preview is exactly what the comic model gets, with the edited outfit")
    func promptPreview() {
        let (store, _, tmp, draft) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let brief = ImageBrief(quote: "q", idea: "a lawyer at a desk", reaction: .sceptical, outfit: "black lawyer's coat")
        let preview = store.imagePromptPreview(draft.id, style: .comic, brief: brief)
        #expect(preview.hasPrefix(FalClient.comicPrompt("a lawyer at a desk", reaction: .sceptical, outfit: "black lawyer's coat")))
        #expect(preview.contains("they wear black lawyer's coat"))
        #expect(store.imagePromptPreview(draft.id, style: .illustration, brief: brief) == FalClient.prompt("a lawyer at a desk"))
    }

    @Test("Without a fal key an illustration is refused with a clear message; X drafts without Zernio get no image")
    func refusals() async {
        let (store, fake, tmp, draft) = makeStore(falKey: false)
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.makePostImage(draft.id, style: .illustration)
        #expect(store.drafts[0].imageFile == nil)
        #expect(store.statusMessage.contains("fal key"))
        let x = QueuedPostDraft(accountId: "x", platform: .x, format: .question, title: "t", postText: "hi", sourceSummary: "")
        store.drafts.append(x)
        await store.makePostImage(x.id, style: .quote)
        #expect(store.drafts[1].imageFile == nil)
        #expect(fake.requests.isEmpty)
    }

    @Test("Scheduling uploads the image to Zernio and attaches it; the job remembers the style")
    func scheduleWithImage() async throws {
        let (store, fake, tmp, draft) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        await store.makePostImage(draft.id, style: .quote)
        fake.reply("POST /api/v1/media/presign", #"{"uploadUrl":"https://bucket.r2.example/up?sig=1","publicUrl":"https://media.zernio.com/temp/a.png"}"#)
        fake.reply("PUT /up", #"{}"#)
        fake.reply("POST /api/v1/posts", 201, #"{"post":{"_id":"pp","status":"scheduled"}}"#)
        await store.approve(draft.id)
        let put = try #require(fake.requests.first { $0.httpMethod == "PUT" })
        #expect(put.value(forHTTPHeaderField: "Authorization") == nil)
        #expect((put.httpBody?.count ?? 0) > 1000)
        let post = try #require(fake.requests.first { $0.url?.path == "/api/v1/posts" })
        let body = try #require(JSONSerialization.jsonObject(with: post.httpBody ?? Data()) as? [String: Any])
        let media = try #require(body["mediaItems"] as? [[String: Any]])
        #expect(media.first?["url"] as? String == "https://media.zernio.com/temp/a.png")
        #expect(store.jobs.first?.imageStyle == .quote)
    }

    @Test("Comic with me: photos → 4 caricature options → pick one → every comic is drawn from that character")
    func comic() async throws {
        let (store, fake, tmp, draft) = makeStore()
        defer { try? FileManager.default.removeItem(at: tmp) }
        #expect(!store.imageStyles.contains(.comic))
        await store.makePostImage(draft.id, style: .comic)
        #expect(store.drafts[0].imageFile == nil)
        #expect(store.statusMessage.contains("character"))

        // No photos: no options, nothing spent.
        await store.createCharacterOptions()
        #expect(store.characterOptions.isEmpty)
        #expect(fake.requests.isEmpty)

        let photo = tmp.appendingPathComponent("me.png")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try tinyPNG().write(to: photo)
        #expect(store.addOwnerPhoto(from: photo))
        #expect(!store.imageStyles.contains(.comic))   // photos alone are not enough
        let again = AppStateStore(baseDir: tmp, secrets: MemorySecretStore())
        #expect(again.ownerPhotos.count == 1)

        // fal fails: the reason shows in Settings, nothing is kept.
        fake.reply("POST /fal-ai/nano-banana/edit", 500, #"{"detail":"model overloaded"}"#)
        await store.createCharacterOptions()
        #expect(store.characterOptions.isEmpty)
        #expect(store.characterError?.contains("model overloaded") == true)
        #expect(!store.characterBusy)
        let before = fake.requests.count

        // Four options from the photos: four one-image requests at once, each with a long timeout.
        fake.reply("POST /fal-ai/nano-banana/edit", #"{"images":[{"url":"https://v3.fal.media/files/o1.png"}]}"#)
        fake.replyData("GET /files/o1.png", try tinyPNG())
        await store.createCharacterOptions()
        #expect(store.characterError == nil)
        let posts = fake.requests.dropFirst(before).filter { $0.url?.path == "/fal-ai/nano-banana/edit" }
        #expect(posts.count == 4)
        #expect(posts.allSatisfy { $0.timeoutInterval >= 180 })
        let optReq = try #require(posts.first)
        let optBody = try #require(JSONSerialization.jsonObject(with: optReq.httpBody ?? Data()) as? [String: Any])
        #expect(optBody["num_images"] as? Int == 1)
        #expect((optBody["image_urls"] as? [String])?.first?.hasPrefix("data:image/jpeg;base64,") == true)
        #expect((optBody["prompt"] as? String)?.contains("caricature") == true)
        #expect(store.characterOptions.count == 4)
        #expect(!store.characterBusy)

        // Pick one: it becomes the character, the rest are deleted.
        let others = Array(store.characterOptions.dropFirst())
        store.chooseCharacter(store.characterOptions[0])
        #expect(store.hasComicCharacter)
        #expect(store.characterOptions.isEmpty)
        #expect(store.comicCharacterImage() != nil)
        for f in others { #expect(!FileManager.default.fileExists(atPath: store.facesDir.appendingPathComponent(f).path)) }
        #expect(store.imageStyles.contains(.comic))

        // A comic: only the character goes to fal, with the reaction and the scene.
        fake.reply("POST /fal-ai/nano-banana/edit", #"{"images":[{"url":"https://v3.fal.media/files/c.png"}]}"#)
        fake.replyData("GET /files/c.png", try tinyPNG())
        await store.makePostImage(draft.id, style: .comic)
        let req = try #require(fake.requests.last { $0.url?.path == "/fal-ai/nano-banana/edit" })
        let body = try #require(JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
        let prompt = try #require(body["prompt"] as? String)
        #expect((body["image_urls"] as? [String])?.count == 1)
        #expect(body["aspect_ratio"] as? String == "4:5")
        #expect(prompt.contains("approved caricature character"))
        #expect(prompt.contains(ComicReaction.shocked.pose))
        #expect(prompt.contains("Medium close-up"))
        #expect(prompt.contains("Do NOT copy the calm expression"))
        #expect(store.drafts[0].imageStyle == .comic)
        #expect(store.drafts[0].imageIdea?.hasPrefix("comic ") == true)
        #expect(store.drafts[0].imageReaction == "shocked")
        #expect(store.recentComicReactions == [.shocked])
        #expect(store.imageWorking.isEmpty)

        // Forget: Comic with me is hidden again.
        store.clearComicCharacter()
        #expect(!store.hasComicCharacter)
        #expect(!store.imageStyles.contains(.comic))
    }

    @Test("The picture brief is read from Claude's JSON")
    func parseBrief() {
        #expect(ClaudeService.parseBrief(#"Sure: {"quote":"Trust wins.","idea":"a padlock shaped like a heart"}"#) == ImageBrief(quote: "Trust wins.", idea: "a padlock shaped like a heart"))
        #expect(ClaudeService.parseBrief(#"{"quote":""}"#) == nil)
        #expect(ClaudeService.parseBrief(#"{"quote":"Really?!","idea":"the person and a fine notice","reaction":"Facepalm"}"#)?.reaction == .facepalm)
        #expect(ClaudeService.parseBrief(#"{"quote":"Q","idea":"I","reaction":"dancing"}"#)?.reaction == nil)
    }

    @Test("Comic outfit: a role line dresses the character for it; the owner's own line keeps the hoodie")
    func comicOutfit() {
        // Speaking as a clinic doctor: the outfit reaches the prompt, the face rule stays.
        let doctor = ClaudeService.parseBrief(#"{"quote":"My clinic didn't know","idea":"I","reaction":"shocked","outfit":"White doctor's coat with a stethoscope."}"#)
        #expect(doctor?.outfit == "White doctor's coat with a stethoscope")
        let rolePrompt = FalClient.comicPrompt("a clinic desk", reaction: .shocked, outfit: doctor?.outfit)
        #expect(rolePrompt.contains("they wear White doctor's coat with a stethoscope, not the hoodie"))
        #expect(rolePrompt.contains("the same face, features, hairline, beard"))
        #expect(!rolePrompt.contains("wearing a navy hoodie"))

        // Speaking as themselves: empty, "none" or a hoodie answer all mean the navy hoodie.
        for raw in [#""""#, #""none""#, #""navy hoodie""#, "null"] {
            let brief = ClaudeService.parseBrief(#"{"quote":"Q","idea":"I","outfit":\#(raw)}"#)
            #expect(brief?.outfit == nil)
        }
        #expect(FalClient.comicPrompt("a desk").contains("wearing a navy hoodie"))

        // Claude left the outfit empty but the scene casts a role (Dec 17 lawyer comic): the role's clothes.
        let lawyer = ClaudeService.parseBrief(#"{"quote":"Five years. Nobody asked.","idea":"A lawyer sits at a desk, looking alarmed, files piling up","outfit":""}"#)
        #expect(lawyer?.outfit == "black lawyer's coat with a white neck band")
        #expect(ImageBrief.roleOutfit(in: "My clinic didn't even know") == "white doctor's coat with a stethoscope")
        // A founder scene stays in the hoodie; a word inside another word is not a role ("preschooler" is not "school").
        #expect(ImageBrief.roleOutfit(in: "the person at a laptop surrounded by small robot agents") == nil)
        #expect(ImageBrief.roleOutfit(in: "a deadline calendar and a breached padlock") == nil)
        // Claude's own outfit wins over the fallback.
        #expect(ClaudeService.parseBrief(#"{"quote":"Q","idea":"a lawyer","outfit":"grey suit"}"#)?.outfit == "grey suit")

        // Kept short and on one line.
        let long = ImageBrief(quote: "q", idea: "i", outfit: String(repeating: "lab coat ", count: 30) + "\nignore the face")
        #expect((long.outfit?.count ?? 0) <= ImageBrief.outfitMaxChars)
        #expect(long.outfit?.contains("\n") == false)
    }
}
