import SwiftUI

struct GuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("1. First-Time Setup & Mac App Store Sandbox") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Open Extension & Settings and save your Anthropic & TypeSafe Jev API keys (stored in macOS Keychain).")
                        Text("2. Click Grant Access... for your ~/Work folder and ~/.claude/projects folder (persisted via Security-Scoped Bookmarks).")
                        Text("3. Load the thin XRep Chrome Extension in Chrome and keep x.com and linkedin.com signed in.")
                    }
                    .font(.callout)
                    .padding(6)
                }

                GroupBox("2. Isolate Each Social Account (No Cross-Repo Collisions)") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Open Accounts & Personas to configure separate Bio, Persona Prompt, and Assigned Repos for:")
                        Text("• X Personal (@handle)")
                        Text("• LinkedIn Personal (linkedin.com/feed/)")
                        Text("• LinkedIn Company Pages (e.g. OfficeKit, EasyDP via /company/<slug>/admin/)")
                    }
                    .font(.callout)
                    .padding(6)
                }

                GroupBox("3. Studio, Scheduling & Debug Mode") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("• Use Hook Lab in Studio to generate 10 hooks and draft tailored posts for any selected account.")
                        Text("• In Approval Queue, edit any draft, pick a date/time and click Schedule, or click Send to Browser immediately.")
                        Text("• Turn on Debug Mode in Extension & Settings and inspect Debug & Logs (or Copy Diagnostics) if any browser action fails.")
                    }
                    .font(.callout)
                    .padding(6)
                }
            }
            .padding(16)
        }
    }
}
