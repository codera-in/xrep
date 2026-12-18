import SwiftUI
import XRepMacCore

struct AccountsView: View {
    @ObservedObject var store: AppStateStore
    @State private var selectedId: String = ""
    @State private var zernioOptions: [SocialPlatform: [ZernioAccount]] = [:]
    @State private var loadingZernio = false
    @State private var zernioNote = ""
    @State private var confirmingRemove = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Who you post as: handle, bio and persona for each account")
                        .font(.headline)
                    Spacer()
                    Button("+ Add Company Page / Account") {
                        let newAcc = SocialAccountProfile(
                            platform: .linkedin,
                            kind: .companyPage,
                            label: "LinkedIn Page · New",
                            targetHandleOrUrl: "https://www.linkedin.com/company/your-page/admin/",
                            assignedRepos: [],
                            bio: "",
                            personaPrompt: "Crisp product updates and practical engineering takeaways.",
                            dailyPostCap: 1,
                            dailyReplyCap: 3
                        )
                        store.accounts.append(newAcc)
                        store.saveAccounts()
                        selectedId = newAcc.id
                    }
                    .buttonStyle(.borderedProminent)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.accounts) { acc in
                            Button(acc.label) {
                                selectedId = acc.id
                            }
                            .buttonStyle(.bordered)
                            .tint(activeId == acc.id ? .accentColor : .secondary)
                        }
                    }
                }

                if let idx = store.accounts.firstIndex(where: { $0.id == activeId }) {
                    let binding = $store.accounts[idx]
                    GroupBox(binding.wrappedValue.label) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                Picker("Platform", selection: binding.platform) {
                                    ForEach(SocialPlatform.allCases, id: \.self) { p in
                                        Text(p.label).tag(p)
                                    }
                                }
                                Picker("Type", selection: binding.kind) {
                                    ForEach(AccountKind.allCases, id: \.self) { k in
                                        Text(k.label).tag(k)
                                    }
                                }
                            }

                            TextField("Account Label", text: binding.label)
                            if binding.wrappedValue.platform == .x {
                                TextField("X handle", text: binding.targetHandleOrUrl, prompt: Text("@yourhandle"))
                            } else {
                                TextField("LinkedIn profile or admin URL", text: binding.targetHandleOrUrl)
                            }

                            zernioPicker(binding)

                            RepoPickerField(store: store, chosen: binding.assignedRepos)

                            Toggle("Draft posts for me every day", isOn: binding.autoDraftOn)
                            HStack(spacing: 12) {
                                Stepper("Posts per day: \(binding.wrappedValue.dailyPostCap)", value: binding.dailyPostCap, in: 1...10)
                                Stepper("Replies per day: \(binding.wrappedValue.dailyReplyCap)", value: binding.dailyReplyCap, in: 0...100)
                            }
                            if binding.wrappedValue.autoDraftOn {
                                TextField(
                                    "Post times",
                                    text: Binding(
                                        // Shows what was typed, even half-typed; invalid times are skipped when drafting.
                                        get: { (binding.wrappedValue.postTimes ?? binding.wrappedValue.draftTimes).joined(separator: ", ") },
                                        set: { binding.wrappedValue.postTimes = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                                    ),
                                    prompt: Text("10:00, 20:00")
                                )
                                Text("Drafts are made at 08:00 (or when the Mac wakes), one per post time, up to Posts per day. You approve each one in Review & Send.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }

                            Text("Background / Bio (isolated to this account)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: binding.bio)
                                .frame(height: 60)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                            Text("Persona & Voice Prompt (never collides with other accounts)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: binding.personaPrompt)
                                .frame(height: 80)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))

                            HStack {
                                if store.accounts.count > 1 {
                                    Button("Remove Account", role: .destructive) {
                                        confirmingRemove = true
                                    }
                                    .confirmationDialog(
                                        "Remove \(binding.wrappedValue.label)?",
                                        isPresented: $confirmingRemove,
                                        titleVisibility: .visible
                                    ) {
                                        Button("Remove Account", role: .destructive) {
                                            store.accounts.removeAll { $0.id == binding.wrappedValue.id }
                                            store.saveAccounts()
                                            selectedId = store.accounts.first?.id ?? ""
                                        }
                                        Button("Cancel", role: .cancel) {}
                                    } message: {
                                        Text("Scheduled posts on Zernio stay intact, but this account profile and voice prompt will be deleted.")
                                    }
                                }
                                Spacer()
                                Button("Save Account") {
                                    // The X account's handle, bio and persona are also what auto-replies use.
                                    store.saveAccountsAndIdentity()
                                    store.statusMessage = "Saved \(binding.wrappedValue.label)"
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .padding(16)
        }
        .onAppear {
            if selectedId.isEmpty { selectedId = store.accounts.first?.id ?? "" }
        }
    }

    /// Which Zernio account this account posts as. The list comes from the platform's Zernio key.
    @ViewBuilder
    private func zernioPicker(_ binding: Binding<SocialAccountProfile>) -> some View {
        let acc = binding.wrappedValue
        let options = zernioOptions[acc.platform] ?? []
        // The saved choice as a picker tag: the connection, plus the page when it is a company page.
        let savedTag = acc.zernioAccountId.map { id in acc.zernioOrganizationUrn.map { "\(id)|\($0)" } ?? id } ?? ""
        HStack(spacing: 8) {
            Picker("Zernio account", selection: Binding(
                get: { savedTag },
                set: { tag in
                    let choice = options.first { $0.id == tag }
                    binding.wrappedValue.zernioAccountId = choice?.accountId
                    binding.wrappedValue.zernioOrganizationUrn = choice?.organizationUrn
                    binding.wrappedValue.zernioAccountName = choice?.name
                    store.saveAccounts()
                }
            )) {
                Text(acc.kind == .companyPage ? "Not linked" : "Default (first connected)").tag("")
                ForEach(options) { Text($0.name).tag($0.id) }
                // Keeps the saved choice visible before the list loads.
                if !savedTag.isEmpty, !options.contains(where: { $0.id == savedTag }) {
                    Text(acc.zernioAccountName ?? savedTag).tag(savedTag)
                }
            }
            .frame(maxWidth: 360)
            Button(loadingZernio ? "Loading…" : "Refresh") { Task { await loadZernio(acc.platform) } }
                .disabled(loadingZernio)
        }
        .task(id: acc.platform) { if zernioOptions[acc.platform] == nil { await loadZernio(acc.platform) } }
        Text(zernioNote.isEmpty ? "Lists the accounts connected in the \(acc.platform.label) Zernio account. Connect a company page in Zernio first, then Refresh." : zernioNote)
            .font(.caption).foregroundStyle(.secondary)
    }

    private func loadZernio(_ platform: SocialPlatform) async {
        loadingZernio = true
        defer { loadingZernio = false }
        do {
            zernioOptions[platform] = try await store.zernioAccounts(platform)
            zernioNote = ""
        } catch {
            zernioNote = "Zernio: \(error.localizedDescription)"
        }
    }

    private var activeId: String {
        selectedId.isEmpty ? (store.accounts.first?.id ?? "") : selectedId
    }
}
