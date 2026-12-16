import Foundation
import Testing
@testable import XRepMacCore

@MainActor
@Suite("Each setting has one home, and saving never resets another setting")
struct SettingsHomeTests {
    private func makeStore(settings: String?) throws -> AppStateStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let settings {
            try Data(settings.utf8).write(to: dir.appendingPathComponent("extension-settings.json"))
        }
        return AppStateStore(baseDir: dir, secrets: MemorySecretStore())
    }

    private func saved(_ store: AppStateStore) -> ExtensionSettingsDocument {
        ExtensionSettingsDocument(data: store.extensionSettingsData())
    }

    @Test("a stale editor copy saves only what was edited, so tracks turned on elsewhere stay on")
    func staleCopyKeepsOtherChanges() throws {
        let store = try makeStore(settings: #"{"handshake":{"enabled":false},"mode":"auto","niches":["a"]}"#)
        let original = saved(store)
        var editing = original
        editing.set("mode", "approval")

        // Meanwhile the owner turns Handshake on somewhere else.
        store.updateExtensionSettings { $0.set("handshake.enabled", true) }

        let changed = editing.changes(since: original)
        #expect(changed.map(\.path) == ["mode"])
        store.updateExtensionSettings { latest in for c in changed { latest.set(c.path, c.value) } }

        let now = saved(store)
        #expect(now.string("mode") == "approval")
        #expect(now.bool("handshake.enabled") == true)
        #expect(now.stringList("niches") == ["a"])
    }

    @Test("handle, bio and persona typed in Essentials move to the X account, and the account is then the source")
    func unifyMovesIdentity() throws {
        let store = try makeStore(settings: #"{"xHandle":"imsedhu","userBio":"I build XRep","personaPrompt":"all lowercase","claudeModel":"claude-sonnet-4-5","productPosts":{"manualNotes":"note"}}"#)
        store.unifySettings()

        let x = store.accounts[store.xAccountIndex!]
        #expect(x.targetHandleOrUrl == "@imsedhu")
        #expect(x.bio == "I build XRep")
        #expect(x.personaPrompt == "all lowercase")
        #expect(store.config.claudeModel == "claude-sonnet-4-5")
        #expect(store.config.manualNotes == "note")

        store.accounts[store.xAccountIndex!].bio = "new bio"
        store.saveAccountsAndIdentity()
        #expect(saved(store).string("userBio") == "new bio")
        #expect(saved(store).string("xHandle") == "imsedhu")
    }

    @Test("an account the owner already wrote is kept, and the test value 'local bio' is dropped")
    func unifyKeepsOwnerValues() throws {
        let store = try makeStore(settings: #"{"xHandle":"other","userBio":"local bio","personaPrompt":"ext persona"}"#)
        let idx = store.xAccountIndex!
        store.accounts[idx].targetHandleOrUrl = "@imsedhu"
        store.accounts[idx].personaPrompt = "my own persona"
        store.unifySettings()

        let doc = saved(store)
        #expect(doc.string("xHandle") == "imsedhu")
        #expect(doc.string("personaPrompt") == "my own persona")
        #expect(doc.string("userBio") != "local bio")
    }

    @Test("unify does nothing before the extension has saved settings")
    func unifyWithoutFile() throws {
        let store = try makeStore(settings: nil)
        store.unifySettings()
        #expect(store.extensionSettingsData() == nil)
    }

    @Test("one model and one copy of notes, shared with the extension")
    func modelAndNotes() throws {
        let store = try makeStore(settings: #"{"enabled":true}"#)
        store.setClaudeModel("claude-sonnet-4-5")
        store.setSessionNotes("shipping the drafter")
        let doc = saved(store)
        #expect(doc.string("claudeModel") == "claude-sonnet-4-5")
        #expect(doc.string("productPosts.manualNotes") == "shipping the drafter")
        #expect(doc.bool("enabled") == true)
    }

    @Test("the Mode picker is the only dry-run control")
    func dryRunFromMode() throws {
        let store = try makeStore(settings: #"{"mode":"dry_run"}"#)
        #expect(store.isDryRun)
        store.updateExtensionSettings { $0.set("mode", "auto") }
        #expect(!store.isDryRun)
    }

    @Test("handles in any form become the bare handle")
    func bareHandle() {
        #expect(AppStateStore.bareXHandle("@imsedhu") == "imsedhu")
        #expect(AppStateStore.bareXHandle(" https://x.com/imsedhu/status/1 ") == "imsedhu")
        #expect(AppStateStore.bareXHandle("") == "")
    }
}
