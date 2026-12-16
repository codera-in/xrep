import Foundation
import Testing
@testable import XRepMacCore

@Suite("The work-folder scan finds nested repos and worktrees")
struct RepoScanTests {
    private func reflog(_ ts: TimeInterval, _ msg: String) -> String {
        "0000 1111 Dev <d@x> \(Int(ts)) +0530\tcommit: \(msg)\n"
    }

    @Test func findsNestedReposAndWorktreesNewestFirst() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("xrep-scan-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let now = Date().timeIntervalSince1970

        // Work/org/app: a normal checkout one level deeper than before, last commit 5 days ago.
        let app = root.appendingPathComponent("org/app")
        try fm.createDirectory(at: app.appendingPathComponent(".git/logs"), withIntermediateDirectories: true)
        try reflog(now - 5 * 86400, "Add billing page").write(to: app.appendingPathComponent(".git/logs/HEAD"), atomically: true, encoding: .utf8)

        // Work/worktrees/app/feature: a worktree whose .git file points into the main repo.
        let wtGit = app.appendingPathComponent(".git/worktrees/feature")
        try fm.createDirectory(at: wtGit.appendingPathComponent("logs"), withIntermediateDirectories: true)
        try reflog(now - 3600, "Ship consent snippet").write(to: wtGit.appendingPathComponent("logs/HEAD"), atomically: true, encoding: .utf8)
        let wt = root.appendingPathComponent("worktrees/app/feature")
        try fm.createDirectory(at: wt, withIntermediateDirectories: true)
        try "gitdir: \(wtGit.path)\n".write(to: wt.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        // Work/old: nothing in the last two weeks.
        let old = root.appendingPathComponent("old")
        try fm.createDirectory(at: old.appendingPathComponent(".git/logs"), withIntermediateDirectories: true)
        try reflog(now - 40 * 86400, "Ancient").write(to: old.appendingPathComponent(".git/logs/HEAD"), atomically: true, encoding: .utf8)

        let repos = GitAndClaudeReader.collectRepos(in: root, days: 3)
        #expect(repos.map(\.name) == ["app/feature", "org/app"])
        #expect(repos.first?.recentCommits == ["Ship consent snippet"])

        // The worktree belongs to project "app", the repo its .git file points into.
        #expect(repos.map(\.project) == ["app", "app"])
        #expect(repos[0].matches(["app"]))

        // The picker lists projects: the worktree is grouped under "app"; "old" is listed too.
        let projects = GitAndClaudeReader.collectProjects(in: root)
        #expect(projects.map(\.name) == ["app", "old"])
        #expect(projects[0].worktrees == 1)
        #expect(projects[1].lastActive != nil)
    }

    @MainActor
    @Test func chosenProjectsArePickedBeforeTheTopEightTrim() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-pick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = AppStateStore(baseDir: dir, secrets: MemorySecretStore())
        // Nine busier repos, then the quiet one the account chose.
        var repos = (1...9).map { RepoSummary(name: "busy\($0)", recentCommits: ["c\($0)"], techStack: [], project: "busy\($0)") }
        repos.append(RepoSummary(name: "quiet/branch", recentCommits: ["Quiet work"], techStack: [], project: "quiet"))
        var acc = store.accounts[0]
        acc.assignedRepos = ["quiet"]
        let text = store.composeTextForTests(BridgeContext(repos: repos, claudeHighlights: [], generatedAt: 0), for: acc)
        #expect(text.contains("Quiet work"))
        #expect(!text.contains("busy1"))
    }

    @MainActor
    @Test func catalogIsStaleAfterADay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xrep-cat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = AppStateStore(baseDir: dir, secrets: MemorySecretStore())
        #expect(store.isRepoCatalogStale())
        let now = Date()
        store.setRepoCatalog(RepoCatalog(scannedAt: now, projects: [RepoProject(name: "app", lastActive: now, worktrees: 0)]))
        #expect(!store.isRepoCatalogStale(now: now.addingTimeInterval(3600)))
        #expect(store.isRepoCatalogStale(now: now.addingTimeInterval(25 * 3600)))
        // Saved, so the next launch has the list without scanning.
        let reopened = AppStateStore(baseDir: dir, secrets: MemorySecretStore())
        #expect(reopened.repoCatalog.projects.map(\.name) == ["app"])
    }

    @Test func screenshotPathsAreNotSessionNotes() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("xrep-sessions-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"[Image: source: /var/folders/l7/abc/orca-paste-1.png]"}}"#,
            #"{"type":"user","message":{"role":"user","content":"[Image #79] add a consent banner to the checkout page"}}"#,
        ].joined(separator: "\n")
        try lines.write(to: dir.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        let notes = GitAndClaudeReader.collectClaudeHighlights(in: dir, days: 3)
        #expect(notes == ["add a consent banner to the checkout page"])
    }
}
