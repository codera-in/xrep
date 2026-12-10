import AppKit
import SwiftUI
import XRepMacCore

struct SettingsView: View {
    @ObservedObject var store: AppStateStore

    var body: some View {
        Form {
            Section("API Keys (macOS Keychain) & Estimated Cost") {
                SecureField("Anthropic API Key", text: $store.anthropicApiKey)
                SecureField("TypeSafe Jev API Key", text: $store.typesafeApiKey)
                Picker("Claude Model", selection: $store.config.claudeModel) {
                    Text("Claude Haiku 4.5 (Fast)").tag("claude-haiku-4-5")
                    Text("Claude Sonnet 4.6 (Quality)").tag("claude-sonnet-4-6")
                }
                HStack {
                    Text("Anthropic Today: \(store.usage.anthropicInputTokensToday) in / \(store.usage.anthropicOutputTokensToday) out")
                    Spacer()
                    Text(String(format: "$%.3f today · $%.2f / 30d", store.usage.anthropicUsdToday, store.usage.anthropicUsd30d))
                        .foregroundStyle(Color.green)
                }
                .font(.caption)
                HStack {
                    Text("TypeSafe Jev Today: \(store.usage.jevEvalsToday) evals")
                    Spacer()
                    Text(String(format: "$%.3f today · $%.2f / 30d", store.usage.jevUsdToday, store.usage.jevUsd30d))
                        .foregroundStyle(Color.green)
                }
                .font(.caption)
                Stepper(
                    "Monthly Budget Alert: $\(Int(store.config.monthlyBudgetUsd))",
                    value: $store.config.monthlyBudgetUsd,
                    in: 1...500,
                    step: 5
                )
            }

            Section("Chrome Extension ↔ Mac App Bridge") {
                HStack {
                    Text("Extension Status")
                    Spacer()
                    Text(store.extensionConnected ? "Connected ✓" : "Waiting for poll on 127.0.0.1:\(store.config.bridgePort)")
                        .foregroundStyle(store.extensionConnected ? Color.green : Color.secondary)
                }
                Toggle("Dry Run Mode (Simulate browser posting)", isOn: $store.config.dryRun)
                Toggle("Debug Mode (Verbose HTTP & DOM failure logs)", isOn: $store.config.debugMode)
            }

            Section("Migrated Extension Fine-Tuning") {
                Picker("X Discovery Source", selection: $store.config.discoverySource) {
                    Text("Both (Search + Home Timeline)").tag("both")
                    Text("Search & Communities Only").tag("search")
                    Text("Home Timeline Only").tag("home")
                }
                Stepper("Min Author Followers: \(store.config.minFollowers)", value: $store.config.minFollowers, in: 0...100000, step: 50)
                Stepper("Max Author Followers: \(store.config.maxFollowers)", value: $store.config.maxFollowers, in: 0...1000000, step: 1000)
                Stepper("Max Post Age (hours): \(store.config.maxPostAgeHours)", value: $store.config.maxPostAgeHours, in: 1...168)
                Stepper("Author Cooldown (hours): \(store.config.authorCooldownHours)", value: $store.config.authorCooldownHours, in: 0...720, step: 6)
                Toggle("LinkedIn Approval-Only Safety", isOn: $store.config.linkedinApprovalOnly)
            }

            Section("Sandbox-Safe Folder Access (Mac App Store Ready)") {
                HStack {
                    Text("Work / Git Repos Folder:")
                    Spacer()
                    Text(store.config.workFolderBookmark == nil ? "Not granted" : "Granted ✓")
                        .foregroundStyle(store.config.workFolderBookmark == nil ? Color.secondary : Color.green)
                    Button("Grant Access...") {
                        if let data = pickFolderBookmark(title: "Select your Work / Git Repos folder") {
                            store.config.workFolderBookmark = data
                            store.saveConfig()
                        }
                    }
                }
                HStack {
                    Text("Claude Sessions (~/.claude/projects):")
                    Spacer()
                    Text(store.config.claudeFolderBookmark == nil ? "Not granted" : "Granted ✓")
                        .foregroundStyle(store.config.claudeFolderBookmark == nil ? Color.secondary : Color.green)
                    Button("Grant Access...") {
                        if let data = pickFolderBookmark(title: "Select ~/.claude/projects folder") {
                            store.config.claudeFolderBookmark = data
                            store.saveConfig()
                        }
                    }
                }
                HStack {
                    Text("Antigravity Brain (~/.gemini/antigravity/brain):")
                    Spacer()
                    Text(store.config.antigravityFolderBookmark == nil ? "Not granted" : "Granted ✓")
                        .foregroundStyle(store.config.antigravityFolderBookmark == nil ? Color.secondary : Color.green)
                    Button("Grant Access...") {
                        if let data = pickFolderBookmark(title: "Select ~/.gemini/antigravity/brain folder") {
                            store.config.antigravityFolderBookmark = data
                            store.saveConfig()
                        }
                    }
                }
                Button("Test Context Scan") {
                    let ctx = store.collectContext()
                    store.statusMessage = "Found \(ctx.repos.count) repos, \(ctx.claudeHighlights.count) Claude + Antigravity highlights"
                }
            }

            Section("Manual Session / Dev Notes") {
                TextField("Fallback notes when bridge/folders aren't used", text: $store.config.manualNotes, axis: .vertical)
                    .lineLimit(3...6)
            }

            Section {
                HStack {
                    Spacer()
                    Button("Save Settings") {
                        store.saveConfig()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private func pickFolderBookmark(title: String) -> Data? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try? url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }
}
