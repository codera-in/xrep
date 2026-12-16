import Foundation
import Testing
@testable import XRepMacCore

@Suite("Extension settings document keeps every key it is not editing")
struct ExtensionSettingsDocumentTests {
    @Test("setting one key leaves unrelated keys untouched")
    func keepsUnknownKeys() throws {
        let original = "{\"claudeModel\":\"claude-haiku-4-5\",\"studio\":{\"x\":1},\"niches\":[\"a\"]}"
        var doc = ExtensionSettingsDocument(data: Data(original.utf8))
        doc.set("claudeModel", "claude-sonnet-4-5")

        let saved = try JSONSerialization.jsonObject(with: doc.data()) as? [String: Any]
        #expect(saved?["claudeModel"] as? String == "claude-sonnet-4-5")
        #expect((saved?["studio"] as? [String: Any])?["x"] as? Int == 1)
        #expect(saved?["niches"] as? [String] == ["a"])
    }

    @Test("a dotted path creates nested objects")
    func nestedPaths() {
        var doc = ExtensionSettingsDocument(data: nil)
        doc.set("engagement.followBackEnabled", false)
        doc.set("engagement.maxFollowBacksPerDay", 12)
        #expect(doc.bool("engagement.followBackEnabled", default: true) == false)
        #expect(doc.int("engagement.maxFollowBacksPerDay") == 12)
    }

    @Test("missing keys read as the fallback")
    func fallbacks() {
        let doc = ExtensionSettingsDocument(data: nil)
        #expect(doc.string("anthropicApiKey", default: "none") == "none")
        #expect(doc.bool("analyticsEnabled") == false)
        #expect(doc.int("dailyTargetMin", default: 50) == 50)
        #expect(doc.stringList("niches").isEmpty)
    }

    @Test("numbers read back whether stored as Int or as a decimal from JSON")
    func numbers() {
        let doc = ExtensionSettingsDocument(data: Data("{\"minDelayMinutes\":6,\"maxDelayMinutes\":18.0}".utf8))
        #expect(doc.int("minDelayMinutes") == 6)
        #expect(doc.int("maxDelayMinutes") == 18)
    }

    @Test("bad JSON starts from an empty object instead of crashing")
    func badJSON() {
        let doc = ExtensionSettingsDocument(data: Data("not json".utf8))
        #expect(doc.root.isEmpty)
    }
}
