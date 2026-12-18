import AppKit
import SwiftUI
import XRepMacCore

/// The Keys & folders tab: set up once. Keys, the one Claude model, context folders, session notes
/// and the bridge.
struct SettingsView: View {
    @ObservedObject var store: AppStateStore
    @State private var notesDraft = ""

    var body: some View {
        Form {
            keysSection
            foldersSection
            bridgeSection
        }
        .formStyle(.grouped)
        .textFieldStyle(.roundedBorder)
        .padding(8)
        .onAppear { notesDraft = store.config.manualNotes }
    }

    // MARK: Keys

    private var keysSection: some View {
        Section("Keys") {
            KeyLines(store: store)
            OwnerPhotosView(store: store)

            Picker("Claude model (Studio and replies)", selection: Binding(
                get: { ClaudeModels.family(of: store.config.claudeModel).rawValue },
                set: { store.setClaudeModel($0) }
            )) {
                Text("Claude Haiku (fast and cheap, recommended)").tag(ClaudeFamily.haiku.rawValue)
                Text("Claude Sonnet (higher quality)").tag(ClaudeFamily.sonnet.rawValue)
            }

            HStack {
                Text("Anthropic today: \(store.usage.anthropicInputTokensToday) in / \(store.usage.anthropicOutputTokensToday) out")
                Spacer()
                Text(String(format: "$%.3f today · $%.2f / 30d", store.usage.anthropicUsdToday, store.usage.anthropicUsd30d))
                    .foregroundStyle(Color.green)
            }
            .font(.caption)
            HStack {
                Text("Jev today: \(store.usage.jevEvalsToday) evals")
                Spacer()
                Text(String(format: "$%.3f today · $%.2f / 30d", store.usage.jevUsdToday, store.usage.jevUsd30d))
                    .foregroundStyle(Color.green)
            }
            .font(.caption)
            Stepper(
                "Monthly budget alert: $\(Int(store.config.monthlyBudgetUsd))",
                value: Binding(
                    get: { store.config.monthlyBudgetUsd },
                    set: { store.config.monthlyBudgetUsd = $0; store.saveConfig() }
                ),
                in: 1...500,
                step: 5
            )
        }
    }

    // MARK: Context folders and notes

    private var foldersSection: some View {
        Section("Context Folders") {
            folderRow("Work / Git repos folder", granted: store.config.workFolderBookmark != nil,
                      title: "Select your Work / Git Repos folder") { store.config.workFolderBookmark = $0 }
            folderRow("Claude sessions (~/.claude/projects)", granted: store.config.claudeFolderBookmark != nil,
                      title: "Select ~/.claude/projects folder") { store.config.claudeFolderBookmark = $0 }
            folderRow("Antigravity brain (~/.gemini/antigravity/brain)", granted: store.config.antigravityFolderBookmark != nil,
                      title: "Select ~/.gemini/antigravity/brain folder") { store.config.antigravityFolderBookmark = $0 }
            Text("Folders starting with a dot are hidden. In the folder picker press ⌘⇧G and paste the path, such as ~/.gemini/antigravity/brain.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Test Context Scan") {
                store.statusMessage = "Scanning folders..."
                Task {
                    let ctx = await store.contextSnapshot(days: 3)
                    store.statusMessage = "Found \(ctx.repos.count) repos, \(ctx.claudeHighlights.count) Claude + Antigravity highlights"
                }
            }
            LabeledContent("Session notes (Studio and product posts)") {
                TextEditor(text: $notesDraft)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 60)
            }
            HStack {
                Spacer()
                Button("Save Notes") {
                    store.setSessionNotes(notesDraft)
                    store.statusMessage = "Notes saved"
                }
                .disabled(notesDraft == store.config.manualNotes)
            }
        }
    }

    private func folderRow(_ label: String, granted: Bool, title: String, save: @escaping (Data) -> Void) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(granted ? "Granted ✓" : "Not granted")
                .foregroundStyle(granted ? Color.green : Color.secondary)
            Button("Grant Access...") {
                if let data = pickFolderBookmark(title: title) {
                    save(data)
                    store.saveConfig()
                }
            }
        }
    }

    // MARK: Bridge

    private var bridgeSection: some View {
        Section("Bridge") {
            HStack {
                Text("Chrome extension")
                Spacer()
                Text(store.extensionConnected ? "Connected ✓" : "Waiting for poll on 127.0.0.1:\(store.config.bridgePort)")
                    .foregroundStyle(store.extensionConnected ? Color.green : Color.secondary)
            }
            Toggle("Debug mode (verbose HTTP and page logs)", isOn: Binding(
                get: { store.config.debugMode },
                set: { store.config.debugMode = $0; store.saveConfig() }
            ))
        }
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
