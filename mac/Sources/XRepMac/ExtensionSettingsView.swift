import SwiftUI
import XRepMacCore

/// Edits the extension's settings in the Mac app. The extension reads them over the bridge.
@MainActor
final class ExtensionSettingsEditor: ObservableObject {
    @Published var doc: ExtensionSettingsDocument
    @Published var status = ""
    /// The settings as they were loaded. Save sends only what changed since, so a copy that went
    /// stale while this screen was open never resets a setting changed elsewhere.
    private var original: ExtensionSettingsDocument
    let store: AppStateStore

    init(store: AppStateStore) {
        self.store = store
        let loaded = ExtensionSettingsDocument(data: store.extensionSettingsData())
        self.doc = loaded
        self.original = loaded
    }

    func reload(quietly: Bool = false) {
        let loaded = ExtensionSettingsDocument(data: store.extensionSettingsData())
        doc = loaded
        original = loaded
        if !quietly { status = "Reloaded." }
    }

    func save() {
        let changed = doc.changes(since: original)
        guard !changed.isEmpty else {
            status = "Nothing changed."
            return
        }
        let ok = store.updateExtensionSettings { latest in
            for item in changed { latest.set(item.path, item.value) }
        }
        reload(quietly: true)
        status = ok
            ? "Saved \(changed.count) change\(changed.count == 1 ? "" : "s"). The Chrome extension picks this up within a few seconds."
            : "Not saved: settings must be a JSON object under 256 KB."
    }

    func text(_ path: String, _ fallback: String = "") -> Binding<String> {
        Binding(get: { self.doc.string(path, default: fallback) }, set: { self.doc.set(path, $0) })
    }

    func flag(_ path: String) -> Binding<Bool> {
        Binding(get: { self.doc.bool(path) }, set: { self.doc.set(path, $0) })
    }

    func number(_ path: String, _ fallback: Int = 0) -> Binding<Int> {
        Binding(get: { self.doc.int(path, default: fallback) }, set: { self.doc.set(path, $0) })
    }

    /// One item per line in the editor, stored as a list of strings.
    func lines(_ path: String) -> Binding<String> {
        Binding(
            get: { self.doc.stringList(path).joined(separator: "\n") },
            set: { newValue in
                let items = newValue
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                self.doc.set(path, items)
            }
        )
    }
}

/// The Settings screen: who you are, what XRep does, and the one-time setup.
struct SettingsTabs: View {
    let store: AppStateStore
    @Binding var part: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader("Settings", subtitle: "Accounts, extension automation, API keys, and context folders")
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 8)

            Picker("", selection: $part) {
                Text("Accounts").tag(0)
                Text("Automation").tag(1)
                Text("Keys & folders").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Divider()

            switch part {
            case 0: AccountsView(store: store)
            case 1: ExtensionSettingsView(store: store)
            default: SettingsView(store: store)
            }
        }
    }
}

/// The Automation tab: what XRep does on X, and when.
struct ExtensionSettingsView: View {
    @StateObject private var editor: ExtensionSettingsEditor

    init(store: AppStateStore) {
        _editor = StateObject(wrappedValue: ExtensionSettingsEditor(store: store))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                runSection
                scheduleSection
                tracksSection
                replyToSection
                analyticsSection
            }
            .formStyle(.grouped)
            // Every field gets a visible border, so it reads as editable (macOS Forms hide borders until focus).
            .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 8) {
                // Status sits on its own line so the buttons always fit, even in a narrow window.
                Text(editor.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack {
                    Spacer()
                    Button("Reload") { editor.reload() }
                        .buttonStyle(.glass)
                    Button("Save Settings") { editor.save() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut("s", modifiers: .command)
                }
            }
            .padding(12)
            .background(.bar)
        }
        // Always show the settings as saved now, not as they were when the app opened.
        .onAppear { editor.reload(quietly: true) }
    }

    private var runSection: some View {
        Section("Run") {
            Toggle("Automation (auto-replies)", isOn: editor.flag("enabled"))
            Picker("Mode", selection: editor.text("mode", "auto")) {
                Text("Auto-Post (sends replies automatically)").tag("auto")
                Text("Approval Queue (review before sending)").tag("approval")
                Text("Dry Run (simulate without sending)").tag("dry_run")
            }
            Toggle("Run in a separate background window", isOn: editor.flag("reuseBackgroundTab"))
            Text("Your X handle, bio and persona are on the X account in Accounts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var scheduleSection: some View {
        Section("Schedule") {
            LabeledContent("Daily target (min / max)") {
                HStack {
                    TextField("", value: editor.number("dailyTargetMin", 50), format: .number).frame(width: 90)
                    TextField("", value: editor.number("dailyTargetMax", 100), format: .number).frame(width: 90)
                }
            }
            LabeledContent("Active hours (start / end)") {
                HStack {
                    TextField("", value: editor.number("activeHoursStart", 6), format: .number).frame(width: 90)
                    TextField("", value: editor.number("activeHoursEnd", 23), format: .number).frame(width: 90)
                }
            }
            LabeledContent("Delay between replies, minutes (min / max)") {
                HStack {
                    TextField("", value: editor.number("minDelayMinutes", 6), format: .number).frame(width: 90)
                    TextField("", value: editor.number("maxDelayMinutes", 18), format: .number).frame(width: 90)
                }
            }
            LabeledContent("Typing speed, ms per key (min / max)") {
                HStack {
                    TextField("", value: editor.number("typingSpeed.minMs", 35), format: .number).frame(width: 90)
                    TextField("", value: editor.number("typingSpeed.maxMs", 95), format: .number).frame(width: 90)
                }
            }
        }
    }

    private var tracksSection: some View {
        Section("Tracks") {
            Toggle("Daily check-in post", isOn: editor.flag("dailyPost.enabled"))
            Picker("Frequency", selection: editor.text("dailyPost.frequency", "4_5_per_week")) {
                Text("4–5 days a week (randomized)").tag("4_5_per_week")
                Text("Every day").tag("daily")
            }
            LabeledContent("Window (start / end)") {
                HStack {
                    TextField("", text: editor.text("dailyPost.windowStart", "19:30")).frame(width: 90)
                    TextField("", text: editor.text("dailyPost.windowEnd", "21:30")).frame(width: 90)
                }
            }
            TextField("Check-in text", text: editor.text("dailyPost.template"), axis: .vertical)
                .lineLimit(2...4)
            Toggle("Vary the wording with Claude", isOn: editor.flag("dailyPost.varyWithClaude"))
            Picker("Posted through", selection: editor.text("dailyPost.via", "chrome")) {
                Text("Zernio").tag("zernio")
                Text("Chrome").tag("chrome")
            }
            .pickerStyle(.segmented)
            if editor.doc.string("dailyPost.via") == "zernio" {
                Text("Each day XRep Studio writes the check-in and schedules it on Zernio at a random time in the window. It goes out even if Chrome or the Mac is off, and shows in Sent as \"Daily check-in\".")
                    .font(.caption).foregroundStyle(.secondary)
                Text(editor.store.nextCheckIn.flatMap { job in job.scheduledFor.map { "Next check-in: \($0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())) · \(ZernioClient.costLabel(for: job.text))" } }
                     ?? (editor.store.hasSecret(AppStateStore.zernioKeyName) ? "Next check-in: scheduled later today or tomorrow, inside the window." : "Save the X Zernio key in Keys & folders, or the check-in is not posted."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Toggle("Reply to mentions", isOn: editor.flag("engagement.replyToMentionsEnabled"))
            Stepper("Mention replies per day: \(editor.doc.int("engagement.maxMentionRepliesPerDay", default: 20))",
                    value: editor.number("engagement.maxMentionRepliesPerDay", 20), in: 0...200)

            Toggle("Safe follow-back", isOn: editor.flag("engagement.followBackEnabled"))
            Stepper("Follow-backs per day: \(editor.doc.int("engagement.maxFollowBacksPerDay", default: 12))",
                    value: editor.number("engagement.maxFollowBacksPerDay", 12), in: 0...50)

            Toggle("Handshake track (connect-request hunter)", isOn: editor.flag("handshake.enabled"))
            Stepper("Handshakes per day: \(editor.doc.int("handshake.dailyTarget", default: 15))",
                    value: editor.number("handshake.dailyTarget", 15), in: 0...50)
            Toggle("Follow on connect", isOn: editor.flag("handshake.followOnConnect"))
            LabeledContent("Handshake search queries (one per line)") {
                TextEditor(text: editor.lines("handshake.queries"))
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 80)
            }
        }
    }

    private var replyToSection: some View {
        Section("What to Reply To") {
            Picker("Discovery source", selection: editor.text("discoverySource", "both")) {
                Text("Search and home timeline").tag("both")
                Text("Search and communities only").tag("search")
                Text("Home timeline only").tag("home")
            }
            LabeledContent("Niches (one per line)") {
                TextEditor(text: editor.lines("niches"))
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 90)
            }
            LabeledContent("Community URLs (one per line)") {
                TextEditor(text: editor.lines("communityUrls"))
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 50)
            }
            LabeledContent("Blocked words (one per line)") {
                TextEditor(text: editor.lines("filters.blockedWords"))
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 80)
            }
            Stepper("Max post age: \(editor.doc.int("filters.maxAgeHours", default: 12)) hours",
                    value: editor.number("filters.maxAgeHours", 12), in: 1...168)
            Stepper("Min likes: \(editor.doc.int("filters.minLikes", default: 0))",
                    value: editor.number("filters.minLikes", 0), in: 0...10000)
            Stepper("Author cooldown: \(editor.doc.int("filters.authorCooldownHours", default: 48)) hours",
                    value: editor.number("filters.authorCooldownHours", 48), in: 0...336)
            Toggle("Skip replies to other replies", isOn: editor.flag("filters.skipReplies"))
            Text("Follower range filters need follower counts, which are off (see Analytics below).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var analyticsSection: some View {
        Section("Analytics (off)") {
            Toggle("Follower counts, follower sync and post analytics", isOn: editor.flag("analyticsEnabled"))
            Text("Off. Follower counts, follower-list scans and the page watcher are paused. Turn this on later, when wanted.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
