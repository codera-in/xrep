import SwiftUI
import XRepMacCore

/// One line per service: name, status (with balance where the service shares it), Test and Change.
/// The key field opens only to add or change a key; saving tests it. Free checks (Zernio, Monid)
/// run when Settings opens; paid checks (Anthropic, Exa) run only on click.
struct KeyLines: View {
    @ObservedObject var store: AppStateStore
    @State private var status: [String: String] = [:]
    @State private var editing: String?
    @State private var draft = ""

    struct Service: Identifiable {
        let id: String       // Keychain name
        let name: String
        let freeCheck: Bool
        let help: String
        /// Nil when the service has no cheap check (fal: the key is checked when an image is made).
        let test: (@MainActor (AppStateStore) async -> String)?
    }

    private var services: [Service] {
        [
            Service(id: "anthropicApiKey", name: "Anthropic", freeCheck: false,
                    help: "Writes every draft. Test sends one tiny request (a fraction of a cent).") { await KeyLines.testAnthropic($0) },
            Service(id: "typesafeApiKey", name: "Jev", freeCheck: false, help: "Optional judgment checks.") { await JevService.testKey($0.secrets.value("typesafeApiKey")).message },
            Service(id: AppStateStore.zernioKeyName(for: .x), name: "Zernio · X", freeCheck: true,
                    help: "Schedules X posts and the daily check-in.") { await $0.testZernio(.x) },
            Service(id: AppStateStore.zernioKeyName(for: .linkedin), name: "Zernio · LinkedIn", freeCheck: true,
                    help: "Schedules LinkedIn posts. Company pages are linked in Settings → Accounts.") { await $0.testZernio(.linkedin) },
            Service(id: KeyChecks.monidKeyName, name: "Monid", freeCheck: true, help: "Weekly research. Test is free.") { await $0.testMonid() },
            Service(id: KeyChecks.exaKeyName, name: "Exa", freeCheck: false,
                    help: "Weekly research. Test runs one tiny search (about $0.004).") { await $0.testExa() },
            Service(id: FalClient.keyName, name: "fal.ai", freeCheck: false,
                    help: "Post images experiment: illustrations ($0.003 cheap, $0.04 better). Checked when an image is made.", test: nil),
        ]
    }

    var body: some View {
        ForEach(services) { s in line(s) }
        Text("Keys stay in the Keychain. They are never shown again or sent to the Chrome extension.")
            .font(.caption).foregroundStyle(.secondary)
            .task { await runFreeChecks() }
    }

    @ViewBuilder
    private func line(_ s: Service) -> some View {
        let saved = store.hasSecret(s.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(s.name).fontWeight(.semibold).frame(width: 130, alignment: .leading).help(s.help)
                statusText(s, saved: saved)
                Spacer(minLength: 4)
                if saved {
                    if let test = s.test {
                        Button("Test") { Task { status[s.id] = "Testing…"; status[s.id] = await test(store) } }
                    }
                    Button("Change") { editing = s.id; draft = "" }.buttonStyle(.link)
                } else if editing != s.id {
                    Button("Add key") { editing = s.id; draft = "" }.buttonStyle(.borderedProminent)
                }
            }
            if editing == s.id {
                HStack {
                    SecureField("Paste the \(s.name) key", text: $draft)
                    Button("Save & test") {
                        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !key.isEmpty else { return }
                        store.secrets.set(s.id, key)
                        store.objectWillChange.send()
                        draft = ""
                        editing = nil
                        if let test = s.test { Task { status[s.id] = "Testing…"; status[s.id] = await test(store) } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") { editing = nil; draft = "" }.buttonStyle(.link)
                }
            }
        }
    }

    private func statusText(_ s: Service, saved: Bool) -> some View {
        let raw = status[s.id]
        let (text, color): (String, Color) = {
            guard saved else { return ("Not set", .secondary) }
            guard let raw else { return ("✓ Saved", .green) }
            if raw == "Testing…" { return (raw, .secondary) }
            let works = raw.hasPrefix("Connected") || raw.lowercased().contains("works")
            guard works else { return ("✕ " + raw, .red) }
            let short = "✓ " + KeyLines.shorten(raw)
            return (short, KeyLines.isLow(raw) ? .orange : .green)
        }()
        return Text(text).font(.caption).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
            .help(raw ?? "").textSelection(.enabled)
    }

    private func runFreeChecks() async {
        for s in services where s.freeCheck && store.hasSecret(s.id) && status[s.id] == nil {
            if let test = s.test { status[s.id] = await test(store) }
        }
    }

    /// "Connected · X @imsedhu · Balance $12.34" → "X @imsedhu · $12.34".
    static func shorten(_ raw: String) -> String {
        var s = raw
        for prefix in ["Connected · ", "Anthropic key works. "] where s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        return s.replacingOccurrences(of: "Balance ", with: "")
    }

    /// A balance under $1 shows orange.
    static func isLow(_ raw: String) -> Bool {
        guard let r = raw.range(of: "Balance $") else { return false }
        let num = raw[r.upperBound...].prefix { $0.isNumber || $0 == "." || $0 == "-" }
        return (Double(num) ?? 99) < 1
    }

    static func testAnthropic(_ store: AppStateStore) async -> String {
        let key = store.secrets.value("anthropicApiKey")
        guard !key.isEmpty else { return "No key saved." }
        do {
            _ = try await ClaudeService.callText(apiKey: key, model: ClaudeFamily.haiku.rawValue,
                                                 systemPrompt: "Reply with OK.", userPrompt: "Say OK.", maxTokens: 12)
            return "Connected · balance at console.anthropic.com"
        } catch {
            return "Anthropic test failed: \(error.localizedDescription)"
        }
    }
}
