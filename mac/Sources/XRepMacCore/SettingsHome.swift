import Foundation

/// Each setting has one home. The X account owns handle, bio and persona; the Keys & folders tab owns
/// the Claude model and session notes. The extension reads copies of them from its settings file,
/// and these functions keep those copies in step. Every write changes only the named keys, on top
/// of the latest saved file, so nothing else the owner set is ever reset.
extension AppStateStore {
    /// The account the X automation posts as.
    public var xAccountIndex: Int? {
        accounts.firstIndex { $0.platform == .x && $0.kind == .personal }
    }

    /// Changes only the keys `change` sets, on top of the settings file as it is now.
    @discardableResult
    public func updateExtensionSettings(_ change: (inout ExtensionSettingsDocument) -> Void) -> Bool {
        var doc = ExtensionSettingsDocument(data: extensionSettingsData())
        change(&doc)
        guard let data = try? doc.data() else { return false }
        return saveExtensionSettings(data)
    }

    /// True when the Operating mode is Dry Run. The mode picker is the only dry-run control.
    public var isDryRun: Bool {
        ExtensionSettingsDocument(data: extensionSettingsData()).string("mode") == "dry_run"
    }

    /// "@imsedhu", "imsedhu" or "https://x.com/imsedhu" become "imsedhu".
    public static func bareXHandle(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www.", "x.com/", "twitter.com/", "@"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        return text.split(separator: "/").first.map(String.init) ?? ""
    }

    /// Copies the X account's handle, bio and persona to the extension, which uses them for replies.
    public func pushXIdentityToExtension() {
        guard let idx = xAccountIndex else { return }
        let acc = accounts[idx]
        updateExtensionSettings { doc in
            doc.set("xHandle", Self.bareXHandle(acc.targetHandleOrUrl))
            doc.set("userBio", acc.bio)
            doc.set("personaPrompt", acc.personaPrompt)
        }
    }

    /// Saves the accounts, and the X account's identity to the extension.
    public func saveAccountsAndIdentity() {
        saveAccounts()
        pushXIdentityToExtension()
    }

    /// One Claude model, used by Studio and by the extension's replies.
    public func setClaudeModel(_ model: String) {
        config.claudeModel = model
        saveJSON(config, to: "config.json")
        updateExtensionSettings { $0.set("claudeModel", model) }
    }

    /// One copy of session notes, used by Studio and by product posts.
    public func setSessionNotes(_ notes: String) {
        config.manualNotes = notes
        saveJSON(config, to: "config.json")
        updateExtensionSettings { $0.set("productPosts.manualNotes", notes) }
    }

    /// Merges the old duplicate settings into their one home, once at launch. A value the owner typed
    /// is kept over a built-in default; nothing is reset. Does nothing before the extension has
    /// saved any settings.
    public func unifySettings() {
        let doc = ExtensionSettingsDocument(data: extensionSettingsData())
        guard !doc.root.isEmpty else { return }

        if let idx = xAccountIndex {
            let defaults = Self.defaultAccounts().first { $0.platform == .x }
            var acc = accounts[idx]
            let handle = Self.bareXHandle(doc.string("xHandle"))
            if Self.bareXHandle(acc.targetHandleOrUrl).isEmpty, !handle.isEmpty { acc.targetHandleOrUrl = "@\(handle)" }
            let bio = doc.string("userBio").trimmingCharacters(in: .whitespacesAndNewlines)
            if !bio.isEmpty, bio != "local bio", acc.bio.isEmpty || acc.bio == defaults?.bio { acc.bio = bio }
            let persona = doc.string("personaPrompt").trimmingCharacters(in: .whitespacesAndNewlines)
            if !persona.isEmpty, acc.personaPrompt.isEmpty || acc.personaPrompt == defaults?.personaPrompt {
                acc.personaPrompt = persona
            }
            if acc.bio == "local bio" { acc.bio = "" }
            accounts[idx] = acc
            saveAccounts()
        }

        // The extension's model is what replies have been using, so it wins.
        let model = doc.string("claudeModel")
        if !model.isEmpty { config.claudeModel = ClaudeModels.family(of: model).rawValue }
        let notes = doc.string("productPosts.manualNotes")
        if config.manualNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !notes.isEmpty {
            config.manualNotes = notes
        }
        // Product Posts was a second daily drafter; daily drafts replace it. Its product list moves
        // into session notes so the daily drafts still know it.
        let products = doc.string("productPosts.productsText").trimmingCharacters(in: .whitespacesAndNewlines)
        if !products.isEmpty, !config.manualNotes.contains(products) {
            config.manualNotes = [config.manualNotes, "Products I'm building:\n\(products)"]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n\n")
        }
        saveJSON(config, to: "config.json")

        pushXIdentityToExtension()
        let finalModel = config.claudeModel
        let finalNotes = config.manualNotes
        updateExtensionSettings { d in
            d.set("claudeModel", finalModel)
            d.set("productPosts.manualNotes", finalNotes)
            d.set("productPosts.enabled", false)
        }
    }
}
