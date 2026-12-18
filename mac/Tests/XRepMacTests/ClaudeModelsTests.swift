import Foundation
import Testing
@testable import XRepMacCore

@Suite("Claude models by family, never by version")
struct ClaudeModelsTests {
    @Test("Any name maps to its family; only Haiku and Sonnet are allowed")
    func family() {
        #expect(ClaudeModels.family(of: "sonnet") == .sonnet)
        #expect(ClaudeModels.family(of: "claude-sonnet-4-5") == .sonnet)
        #expect(ClaudeModels.family(of: "claude-haiku-4-5") == .haiku)
        #expect(ClaudeModels.family(of: "") == .haiku)
        #expect(ClaudeModels.isAllowed("haiku"))
        #expect(ClaudeModels.isAllowed("claude-sonnet-4-5"))
        #expect(!ClaudeModels.isAllowed("claude-opus-5-5"))
    }

    @Test("The newest model of the family is picked from the model list")
    func newest() throws {
        let list = #"""
        {"data":[
          {"id":"claude-opus-5-5","created_at":"2026-10-01T00:00:00Z"},
          {"id":"claude-sonnet-5","created_at":"2026-05-01T00:00:00Z"},
          {"id":"claude-sonnet-5-5","created_at":"2026-09-01T00:00:00Z"},
          {"id":"claude-haiku-4-5","created_at":"2025-10-01T00:00:00Z"},
          {"id":"claude-haiku-5-5","created_at":"2026-09-15T00:00:00Z"}
        ]}
        """#
        let data = Data(list.utf8)
        #expect(ClaudeModels.pickNewest(data, family: .sonnet) == "claude-sonnet-5-5")
        #expect(ClaudeModels.pickNewest(data, family: .haiku) == "claude-haiku-5-5")
        #expect(ClaudeModels.pickNewest(Data("{}".utf8), family: .haiku) == nil)
    }

    @Test("Thinking is switched off the way each family accepts")
    func thinking() {
        #expect(ClaudeModels.thinkingOff(for: "claude-haiku-5-5")?["type"] as? String == "disabled")
        #expect(ClaudeModels.thinkingOff(for: "claude-sonnet-5-5")?["type"] as? String == "between_tools")
        #expect(ClaudeModels.thinkingOff(for: "claude-haiku-4-5") == nil)
    }

    @Test("Cost uses the family's current prices, and Claude 4 prices for old IDs")
    func pricing() {
        #expect(abs(ClaudeService.estimateAnthropicUsd(model: "haiku", inputTokens: 1_000_000, outputTokens: 1_000_000) - 0.60) < 0.0001)
        #expect(abs(ClaudeService.estimateAnthropicUsd(model: "claude-sonnet-5-5", inputTokens: 1_000_000, outputTokens: 0) - 2.0) < 0.0001)
        #expect(abs(ClaudeService.estimateAnthropicUsd(model: "claude-sonnet-4-5", inputTokens: 1_000_000, outputTokens: 0) - 3.0) < 0.0001)
    }
}
