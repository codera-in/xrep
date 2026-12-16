import Foundation

public enum GitAndClaudeReader {
    public static func redactSecrets(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        var out = input
        let patterns: [(String, String)] = [
            (#"sk-ant-[A-Za-z0-9_-]{8,}"#, "[REDACTED_ANTHROPIC_KEY]"),
            (#"\bsk-[A-Za-z0-9_-]{16,}\b"#, "[REDACTED_KEY]"),
            (#"\bghp_[A-Za-z0-9]{16,}\b"#, "[REDACTED_GITHUB_TOKEN]"),
            (#"\bAIza[0-9A-Za-z_-]{20,}\b"#, "[REDACTED_GOOGLE_KEY]"),
            (#"(?i)Bearer\s+[A-Za-z0-9._-]{12,}"#, "Bearer [REDACTED]"),
            (#"(?m)^([A-Z0-9_]{3,}\s*=\s*)(?!\[REDACTED)(\S+)$"#, "$1[REDACTED]"),
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(out.startIndex..., in: out)
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: replacement)
            }
        }
        return out
    }

    /// Reads `.git/logs/HEAD` directly via FileManager (no `/usr/bin/git` subprocess needed, MAS Sandbox safe).
    public static func parseGitReflog(contents: String, sinceTimestamp: TimeInterval) -> [String] {
        var commits: [String] = []
        let lines = contents.split(separator: "\n", omittingEmptySubsequences: true)
        for line in lines.reversed() {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let metaTokens = parts[0].split(separator: " ")
            // Format: <old> <new> <name> <email> <unix_ts> <tz>
            if metaTokens.count >= 2,
               let tzIdx = metaTokens.indices.last,
               tzIdx >= 1,
               let ts = TimeInterval(metaTokens[tzIdx - 1]),
               ts < sinceTimestamp {
                continue
            }
            let message = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if message.hasPrefix("commit: ") {
                commits.append(redactSecrets(String(message.dropFirst("commit: ".count))))
            } else if message.hasPrefix("commit (initial): ") {
                commits.append(redactSecrets(String(message.dropFirst("commit (initial): ".count))))
            }
            if commits.count >= 10 { break }
        }
        return commits
    }

    public static func detectTechStack(in repoURL: URL) -> [String] {
        var stack: [String] = []
        let fm = FileManager.default
        let pkgURL = repoURL.appendingPathComponent("package.json")
        if let data = try? Data(contentsOf: pkgURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let deps = (obj["dependencies"] as? [String: Any] ?? [:])
                .merging(obj["devDependencies"] as? [String: Any] ?? [:]) { a, _ in a }
            for key in ["typescript", "vite", "react", "next", "vue", "svelte", "tailwindcss", "vitest"] where deps[key] != nil {
                stack.append(key)
            }
        }
        if fm.fileExists(atPath: repoURL.appendingPathComponent("Package.swift").path) { stack.append("swift") }
        if fm.fileExists(atPath: repoURL.appendingPathComponent("Cargo.toml").path) { stack.append("rust") }
        if fm.fileExists(atPath: repoURL.appendingPathComponent("pyproject.toml").path) { stack.append("python") }
        return Array(stack.prefix(6))
    }

    /// Repos are often committed to less often than every 3 days, so the repo scan looks back at least this far.
    public static let repoWindowDays = 14
    /// How deep under the work folder to look for repos (Work/org/repo, Work/worktrees/repo/branch).
    public static let repoSearchDepth = 3
    public static let maxRepos = 8
    static let skippedFolders: Set<String> = ["node_modules", "build", "dist", "DerivedData", "Pods", "vendor", "target"]

    /// The git folder for a checkout: `.git` itself, or for a worktree the folder its `.git` file points to.
    static func gitDirectory(for repoURL: URL) -> URL? {
        let dotGit = repoURL.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue { return dotGit }
        guard let text = try? String(contentsOf: dotGit, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        let path = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : repoURL.appendingPathComponent(path).standardizedFileURL
    }

    /// Newest entry time in a reflog, for ranking repos by recent activity.
    static func newestReflogTime(_ contents: String) -> TimeInterval {
        var newest: TimeInterval = 0
        for line in contents.split(separator: "\n") {
            let meta = line.split(separator: "\t", maxSplits: 1).first ?? ""
            let tokens = meta.split(separator: " ")
            if tokens.count >= 2, let ts = TimeInterval(tokens[tokens.count - 2]) { newest = max(newest, ts) }
        }
        return newest
    }

    /// Finds checkouts and worktrees up to `repoSearchDepth` folders deep under the work folder.
    static func findRepoFolders(in root: URL) -> [URL] {
        var found: [URL] = []
        func walk(_ dir: URL, _ depth: Int) {
            if gitDirectory(for: dir) != nil && depth > 0 {
                found.append(dir)
                return
            }
            guard depth < repoSearchDepth,
                  let entries = try? FileManager.default.contentsOfDirectory(
                      at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
                  ) else { return }
            for entry in entries where !skippedFolders.contains(entry.lastPathComponent) {
                if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { walk(entry, depth + 1) }
            }
        }
        walk(root, 0)
        return found
    }

    /// The project a checkout belongs to: a worktree belongs to the repo its `.git` file points into
    /// (`<repo>/.git/worktrees/<name>`), any other checkout is its own folder.
    static func projectName(for repoURL: URL) -> String {
        if let gitDir = gitDirectory(for: repoURL) {
            let parts = gitDir.standardizedFileURL.pathComponents
            if let dotGit = parts.lastIndex(of: ".git"), dotGit > 0, parts.count > dotGit + 1, parts[dotGit + 1] == "worktrees" {
                return parts[dotGit - 1]
            }
        }
        return repoURL.lastPathComponent
    }

    /// Every project under the work folder, newest activity first, with how many worktrees it has.
    /// Projects with no git history at all are listed last, without a date.
    public static func collectProjects(in workURL: URL) -> [RepoProject] {
        var byName: [String: (newest: TimeInterval, worktrees: Int)] = [:]
        for dir in findRepoFolders(in: workURL) {
            let name = projectName(for: dir)
            let isWorktree = gitDirectory(for: dir).map { $0.lastPathComponent != ".git" } ?? false
            let raw = gitDirectory(for: dir).flatMap { try? String(contentsOf: $0.appendingPathComponent("logs/HEAD"), encoding: .utf8) }
            let newest = raw.map(newestReflogTime) ?? 0
            var entry = byName[name] ?? (0, 0)
            entry.newest = max(entry.newest, newest)
            if isWorktree { entry.worktrees += 1 }
            byName[name] = entry
        }
        return byName
            .map { RepoProject(name: $0.key, lastActive: $0.value.newest > 0 ? Date(timeIntervalSince1970: $0.value.newest) : nil, worktrees: $0.value.worktrees) }
            .sorted { ($0.lastActive ?? .distantPast, $1.name) > ($1.lastActive ?? .distantPast, $0.name) }
    }

    /// Repos with commits in the window, newest first. `limit` nil returns all of them, so an
    /// account's chosen projects can be picked out before the list is trimmed.
    public static func collectRepos(in workURL: URL, days: Int = 3, limit: Int? = maxRepos) -> [RepoSummary] {
        let cutoff = Date().timeIntervalSince1970 - Double(max(days, repoWindowDays)) * 86400
        var ranked: [(repo: RepoSummary, newest: TimeInterval)] = []
        for dir in findRepoFolders(in: workURL) {
            guard let gitDir = gitDirectory(for: dir),
                  let raw = try? String(contentsOf: gitDir.appendingPathComponent("logs/HEAD"), encoding: .utf8) else { continue }
            let commits = parseGitReflog(contents: raw, sinceTimestamp: cutoff)
            guard !commits.isEmpty else { continue }
            // Worktrees are named after their repo and branch folder: "easydp-api/js-consent-snippet".
            // Compare resolved paths: /var and /private/var name the same temp folder.
            let rootParts = workURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let dirParts = dir.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            let rel = dirParts.starts(with: rootParts)
                ? dirParts.dropFirst(rootParts.count).joined(separator: "/")
                : dir.lastPathComponent
            let name = rel.hasPrefix("worktrees/") ? String(rel.dropFirst("worktrees/".count)) : rel
            let repo = RepoSummary(name: name, recentCommits: commits, techStack: detectTechStack(in: dir), project: projectName(for: dir))
            ranked.append((repo, newestReflogTime(raw)))
        }
        let sorted = ranked.sorted { $0.newest > $1.newest }.map(\.repo)
        return limit.map { Array(sorted.prefix($0)) } ?? sorted
    }

    /// Session files can be hundreds of MB. Only the newest part is read, which is enough for recent highlights.
    static let maxSessionBytes = 2_000_000

    /// Returns the last `maxBytes` of a file as text, dropping a partial first line. Whole small files are returned as-is.
    static func readTail(of url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = UInt64(max(0, Int(size) - maxBytes))
        guard (try? handle.seek(toOffset: start)) != nil else { return nil }
        guard let data = try? handle.readToEnd() else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        return text
    }

    public static func collectClaudeHighlights(in claudeURL: URL, days: Int = 3) -> [String] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        guard let enumerator = fm.enumerator(
            at: claudeURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [(URL, Date)] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard vals?.isRegularFile == true, let mtime = vals?.contentModificationDate, mtime >= cutoff else {
                continue
            }
            files.append((fileURL, mtime))
        }
        files.sort { $0.1 > $1.1 }

        var highlights: [String] = []
        for (fileURL, _) in files.prefix(12) {
            guard let raw = Self.readTail(of: fileURL, maxBytes: Self.maxSessionBytes) else { continue }
            for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
                if highlights.count >= 15 { break }
                guard let data = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let msg = obj["message"] as? [String: Any]
                let role = (obj["type"] as? String) ?? (obj["role"] as? String) ?? (msg?["role"] as? String)
                guard role == "user" else { continue }
                let content = msg?["content"] ?? obj["content"]
                var text = ""
                if let s = content as? String {
                    text = s
                } else if let arr = content as? [[String: Any]] {
                    text = arr
                        .filter { ($0["type"] as? String) == "text" }
                        .compactMap { $0["text"] as? String }
                        .joined(separator: " ")
                }
                let cleaned = redactSecrets(
                    text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
                // Pasted screenshots show up as "[Image: source: /path…]"; they say nothing about the work.
                let withoutImages = cleaned
                    .replacingOccurrences(of: #"\[Image: source: [^\]]*\]"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\[Image #\d+\]"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                if withoutImages.count >= 18 && !withoutImages.hasPrefix("<") && !withoutImages.hasPrefix("[Image") {
                    highlights.append(String(withoutImages.prefix(180)))
                }
            }
        }
        return Array(highlights.prefix(15))
    }

    /// Reads recent Antigravity brain artifacts (plans/walkthroughs) and transcript user requests.
    public static func collectAntigravityHighlights(in brainURL: URL, days: Int = 3) -> [String] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        guard let convDirs = try? fm.contentsOfDirectory(
            at: brainURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let sortedDirs = convDirs
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return d0 > d1
            }

        var highlights: [String] = []
        for dir in sortedDirs.prefix(10) {
            if highlights.count >= 15 { break }
            let transcript = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if let raw = try? String(contentsOf: transcript, encoding: .utf8) {
                for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
                    if highlights.count >= 15 { break }
                    guard let data = line.data(using: .utf8),
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                    let role = (obj["role"] as? String) ?? (obj["type"] as? String) ?? ""
                    guard role == "user" || role == "user_request" else { continue }
                    if let text = (obj["text"] as? String) ?? (obj["content"] as? String) {
                        let cleaned = redactSecrets(
                            text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        if cleaned.count >= 12 && !cleaned.hasPrefix("<") {
                            highlights.append("[Antigravity] " + String(cleaned.prefix(160)))
                        }
                    }
                }
            }

            if let mdFiles = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                for file in mdFiles where file.pathExtension == "md" {
                    if highlights.count >= 15 { break }
                    let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    guard mtime >= cutoff, let md = try? String(contentsOf: file, encoding: .utf8) else { continue }
                    let firstHeading = md
                        .split(separator: "\n")
                        .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                        .map(String.init) ?? file.deletingPathExtension().lastPathComponent
                    let cleaned = redactSecrets(firstHeading.trimmingCharacters(in: .whitespacesAndNewlines))
                    if cleaned.count >= 6 {
                        highlights.append("[Antigravity Doc] " + String(cleaned.prefix(150)))
                    }
                }
            }
        }
        return Array(highlights.prefix(15))
    }

    /// For the scan log: whether a granted folder can actually be opened ("opens /path (N items)").
    public static func bookmarkStatus(_ data: Data?) -> String {
        guard let data else { return "not set" }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return "set but cannot be opened (grant it again)"
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let count = (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) ?? -1
        let access = accessed ? "" : ", access refused"
        return count < 0
            ? "\(url.path) unreadable\(access)\(stale ? ", stale" : "")"
            : "\(url.path) (\(count) items\(access)\(stale ? ", stale" : ""))"
    }

    public static func withBookmark<T>(data: Data?, fallbackPath: String? = nil, _ work: (URL) -> T) -> T? {
        if let data {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }
                return work(url)
            }
        }
        if let fallbackPath {
            let url = URL(fileURLWithPath: fallbackPath)
            if FileManager.default.fileExists(atPath: url.path) {
                return work(url)
            }
        }
        return nil
    }
}
