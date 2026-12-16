import SwiftUI
import XRepMacCore

/// Chosen projects as chips, plus a Choose… button that opens a searchable multi-select list from
/// the daily scan. None chosen means all active projects.
struct RepoPickerField: View {
    @ObservedObject var store: AppStateStore
    @Binding var chosen: [String]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Projects this account talks about")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(chosen, id: \.self) { name in
                            HStack(spacing: 4) {
                                Text(name).font(.caption)
                                Button {
                                    chosen.removeAll { $0 == name }
                                } label: {
                                    Image(systemName: "xmark").font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(name)")
                            }
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                    }
                }
                Button("Choose…") { open = true }
                    .popover(isPresented: $open, arrowEdge: .bottom) {
                        RepoPickerList(store: store, chosen: $chosen, done: { open = false })
                    }
            }
            Text(chosen.isEmpty ? "None chosen = all your active projects." : "Only these projects are used for this account's drafts.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .onAppear { store.refreshRepoCatalogIfStale() }
    }
}

private struct RepoPickerList: View {
    @ObservedObject var store: AppStateStore
    @Binding var chosen: [String]
    let done: () -> Void
    @State private var search = ""
    @State private var scanning = false

    private var rows: [RepoProject] {
        var list = store.repoCatalog.projects
        // Names typed before the picker existed stay visible and selectable.
        for name in chosen where !list.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            list.append(RepoProject(name: name, lastActive: nil, worktrees: 0))
        }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? list : list.filter { $0.name.lowercased().contains(q) }
    }

    private func isOn(_ name: String) -> Bool {
        chosen.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search \(store.repoCatalog.projects.count) projects", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(8)
            Divider()
            if rows.isEmpty {
                Text(store.repoCatalog.scannedAt == nil ? "No scan yet. Click Rescan now." : "No projects match.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List(rows) { project in
                    Toggle(isOn: Binding(
                        get: { isOn(project.name) },
                        set: { on in
                            if on { chosen.append(project.name) } else { chosen.removeAll { $0.caseInsensitiveCompare(project.name) == .orderedSame } }
                        }
                    )) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(project.name)
                                if project.worktrees > 0 {
                                    Text("\(project.worktrees) worktree\(project.worktrees == 1 ? "" : "s") included")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(project.lastActive.map { $0.formatted(.relative(presentation: .named)) } ?? "—")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
                .listStyle(.plain)
            }
            Divider()
            HStack {
                Text(scannedLine).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(scanning ? "Scanning…" : "Rescan now") {
                    scanning = true
                    Task {
                        await store.refreshRepoCatalog()
                        scanning = false
                    }
                }
                .disabled(scanning)
                Button("Done", action: done).buttonStyle(.borderedProminent)
            }
            .padding(8)
        }
        .frame(width: 380, height: 420)
    }

    private var scannedLine: String {
        guard let at = store.repoCatalog.scannedAt else { return "Not scanned yet" }
        return "Scanned \(at.formatted(.relative(presentation: .named))) · rescans daily"
    }
}
