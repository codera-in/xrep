import SwiftUI
import XRepMacCore

struct AccountsView: View {
    @ObservedObject var store: AppStateStore
    @State private var selectedId: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Per-Account Persona, Bio & Repo Isolation")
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
                            TextField("Handle or LinkedIn Admin URL", text: binding.targetHandleOrUrl)

                            TextField(
                                "Assigned Repos (comma-separated, isolated to this account)",
                                text: Binding(
                                    get: { binding.wrappedValue.assignedRepos.joined(separator: ", ") },
                                    set: { binding.wrappedValue.assignedRepos = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                                )
                            )

                            HStack(spacing: 12) {
                                Stepper("Posts/Day: \(binding.wrappedValue.dailyPostCap)", value: binding.dailyPostCap, in: 1...10)
                                Stepper("Replies/Day: \(binding.wrappedValue.dailyReplyCap)", value: binding.dailyReplyCap, in: 0...100)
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
                                        store.accounts.removeAll { $0.id == binding.wrappedValue.id }
                                        store.saveAccounts()
                                        selectedId = store.accounts.first?.id ?? ""
                                    }
                                }
                                Spacer()
                                Button("Save Account Profile") {
                                    store.saveAccounts()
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

    private var activeId: String {
        selectedId.isEmpty ? (store.accounts.first?.id ?? "") : selectedId
    }
}
